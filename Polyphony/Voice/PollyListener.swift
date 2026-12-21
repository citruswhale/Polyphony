//
//  PollyListener.swift
//  Polyphony
//

import AppKit
import AVFoundation
import Observation
import OSLog
import Speech

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Polyphony", category: "Polly")

/// Listens to the microphone on-device and responds to "Hey Polly, …".
///
/// Everything runs locally with `SpeechAnalyzer`; no audio is recorded or
/// sent anywhere. The microphone keeps running the whole time; anything heard
/// while Polly is talking (her own voice) is ignored.
@Observable
final class PollyListener {
    enum State: Equatable {
        case off
        case preparing
        case listening
        case failed(String)
    }

    /// What Polly is waiting for after a partial command.
    private enum Pending {
        case none
        case command(until: Date)
        case minutes(until: Date, retried: Bool)
        case ide(until: Date)
    }

    private(set) var state: State = .off
    private(set) var lastHeard = ""
    private(set) var lastReply = ""

    var isEnabled: Bool {
        get {
            access(keyPath: \.isEnabled)
            return UserDefaults.standard.bool(forKey: Preferences.Key.listeningEnabled)
        }
        set {
            withMutation(keyPath: \.isEnabled) {
                UserDefaults.standard.set(newValue, forKey: Preferences.Key.listeningEnabled)
            }
            newValue ? start() : stop()
        }
    }

    @ObservationIgnored private var listeningTask: Task<Void, Never>?
    @ObservationIgnored private var captureSession: AVCaptureSession?
    @ObservationIgnored private var pending: Pending = .none
    @ObservationIgnored private let speaker = Speaker()
    /// Transcripts finalized before this moment are Polly hearing herself.
    @ObservationIgnored private var ignoreTranscriptsUntil = Date.distantPast

    /// How long Polly waits for a follow-up answer.
    private let followUpWindow: TimeInterval = 15

    // MARK: Lifecycle

    func startIfEnabled() {
        if isEnabled { start() }
    }

    func start() {
        guard listeningTask == nil else { return }
        listeningTask = Task {
            // Keep listening: if the audio pipeline ends unexpectedly, rebuild it.
            while !Task.isCancelled {
                let shouldRetry = await run()
                guard shouldRetry, !Task.isCancelled else { break }
                logger.error("Listening stopped unexpectedly; restarting in 2 seconds")
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        listeningTask?.cancel()
        listeningTask = nil
        captureSession?.stopRunning()
        captureSession = nil
        pending = .none
        state = .off
    }

    /// Runs one listening session. Returns `true` if it ended in a way that
    /// is worth retrying automatically.
    private func run() async -> Bool {
        state = .preparing
        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw ListenerError.microphoneDenied
            }
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
                throw ListenerError.unsupported
            }

            let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)

            // Downloads the on-device speech model the first time.
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }

            guard let microphone = AVCaptureDevice.default(for: .audio) else {
                throw ListenerError.noMicrophone
            }
            let provider = try await CaptureInputSequenceProvider.providerWithSession(
                from: microphone,
                compatibleWith: [transcriber]
            )
            try Task.checkCancellation()

            let inputs = provider.analyzerInputs
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            captureSession = provider.captureSession
            provider.captureSession.startRunning()
            state = .listening
            logger.info("Listening for Hey Polly")

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    _ = try await analyzer.analyzeSequence(inputs)
                }
                group.addTask {
                    // Only act on finalized phrases; volatile ones are still changing.
                    for try await result in transcriber.results where result.isFinal {
                        await self.handle(transcript: String(result.text.characters))
                    }
                }
                try await group.next()
                group.cancelAll()
            }
            // The audio or results stream ended without an error.
            captureSession?.stopRunning()
            captureSession = nil
            return true
        } catch is CancellationError {
            // Stopped by the user.
            return false
        } catch let error as ListenerError {
            // Permission or hardware problems won't fix themselves by retrying.
            logger.error("Listening failed: \(error.localizedDescription, privacy: .public)")
            captureSession?.stopRunning()
            captureSession = nil
            listeningTask = nil
            state = .failed(error.localizedDescription)
            return false
        } catch {
            logger.error("Listening error: \(error.localizedDescription, privacy: .public)")
            captureSession?.stopRunning()
            captureSession = nil
            state = .failed(error.localizedDescription)
            return true
        }
    }

    // MARK: Conversation

    private func handle(transcript: String) async {
        let normalized = VoiceCommandParser.normalize(transcript)
        guard !normalized.isEmpty else { return }

        guard Date.now >= ignoreTranscriptsUntil else {
            logger.debug("Ignored speech while Polly was talking")
            return
        }

        // The wake word always starts a fresh request.
        if let afterWakeWord = VoiceCommandParser.textAfterWakeWord(in: normalized) {
            lastHeard = transcript
            logger.info("Heard command: \(transcript, privacy: .private)")
            pending = .none
            if afterWakeWord.isEmpty {
                // Just "Hey Polly" — the rest of the sentence often arrives as a
                // separate transcript. Chime (instead of talking over the user)
                // and treat the next thing said as the command.
                pending = .command(until: .now.addingTimeInterval(followUpWindow))
                lastReply = String(localized: "Listening…")
                if let chime = NSSound(named: "Glass") {
                    chime.volume = 1.0
                    chime.play()
                }
            } else {
                await perform(VoiceCommandParser.command(from: afterWakeWord))
            }
            return
        }

        // Otherwise, only listen if Polly just asked a question.
        switch pending {
        case .none:
            return
        case .command(let until) where until > .now:
            lastHeard = transcript
            logger.info("Heard command: \(transcript, privacy: .private)")
            pending = .none
            await perform(VoiceCommandParser.command(from: normalized))
        case .minutes(let until, let retried) where until > .now:
            lastHeard = transcript
            logger.info("Heard command: \(transcript, privacy: .private)")
            pending = .none
            if VoiceCommandParser.isCancel(normalized) {
                await reply("Okay, no problem.")
            } else if let minutes = VoiceCommandParser.minutes(in: normalized) {
                await startSession(minutes: minutes)
            } else if !retried {
                pending = .minutes(until: .now.addingTimeInterval(followUpWindow), retried: true)
                await reply("Sorry, how many minutes? For example, say 25 minutes.")
            } else {
                await reply("Sorry, I didn't catch that. Let's try again later.")
            }
        case .ide(let until) where until > .now:
            lastHeard = transcript
            logger.info("Heard command: \(transcript, privacy: .private)")
            pending = .none
            await setIDE(spokenName: normalized)
        default:
            pending = .none
        }
    }

    private func perform(_ command: VoiceCommandParser.Command) async {
        switch command {
        case .startSession(let minutes):
            do {
                _ = try CodingSession.validatedIDE()
            } catch {
                await reply(error.localizedDescription)
                return
            }
            if let minutes {
                await startSession(minutes: minutes)
            } else {
                pending = .minutes(until: .now.addingTimeInterval(followUpWindow), retried: false)
                await reply("How many minutes would you like to focus for?")
            }

        case .setIDE(let spokenName):
            if let spokenName {
                await setIDE(spokenName: spokenName)
            } else {
                pending = .ide(until: .now.addingTimeInterval(followUpWindow))
                await reply("Which IDE would you like to use?")
            }

        case .stopTimer:
            if FocusTimer.activeEndDate != nil {
                FocusTimer.stop()
                await reply("Okay, I stopped your focus timer.")
            } else {
                await reply("You don't have a focus timer running.")
            }

        case .unknown:
            await reply("Sorry, I didn't get that. Try saying: I'm starting my coding session.")
        }
    }

    private func startSession(minutes: Int) async {
        let clamped = min(max(minutes, FocusTimer.minimumMinutes), FocusTimer.maximumMinutes)
        do {
            let ide = try CodingSession.validatedIDE()
            try await CodingSession.start(minutes: clamped)
            await reply("You're all set! \(ide.name) is open and your \(clamped) minute focus timer has started. Happy coding!")
        } catch {
            await reply(error.localizedDescription)
        }
    }

    private func setIDE(spokenName: String) async {
        guard let ide = IDE.match(spoken: spokenName) else {
            await reply(PolyphonyError.ideNotInstalled(spokenName).localizedDescription)
            return
        }
        guard ide.isInstalled else {
            await reply(PolyphonyError.ideNotInstalled(ide.name).localizedDescription)
            return
        }
        Preferences.ide = ide
        await reply("Done! Your IDE is now set to \(ide.name).")
    }

    /// Speaks a reply. The microphone stays on; transcripts that finish while
    /// Polly is talking (plus a short tail for the transcriber to catch up)
    /// are ignored so she doesn't respond to herself.
    private func reply(_ text: String) async {
        lastReply = text
        logger.info("Reply: \(text, privacy: .public)")
        ignoreTranscriptsUntil = .distantFuture
        await speaker.speak(text)
        ignoreTranscriptsUntil = .now.addingTimeInterval(1.0)
    }
}

private enum ListenerError: LocalizedError {
    case microphoneDenied
    case noMicrophone
    case unsupported

    var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            String(localized: "Polyphony needs microphone access. Turn it on in System Settings › Privacy & Security › Microphone.")
        case .noMicrophone:
            String(localized: "No microphone was found.")
        case .unsupported:
            String(localized: "On-device speech recognition isn't available on this Mac.")
        }
    }
}
