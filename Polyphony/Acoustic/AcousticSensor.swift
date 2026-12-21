//
//  AcousticSensor.swift
//  Polyphony
//
//  Plays a quiet near-ultrasonic tone and listens for its echo. Hand
//  movement near the Mac Doppler-shifts the echo, which we turn into gestures.
//

import AVFoundation
import Observation
import OSLog

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Polyphony", category: "Acoustic")

/// Phase accumulator for the tone generator (touched only on the render thread).
private nonisolated final class ToneState: @unchecked Sendable {
    var phase = 0.0
}

@Observable
final class AcousticSensor {
    enum State: Equatable {
        case off
        case starting
        case running
        case failed(String)
    }

    // MARK: Live readings (drive the visualisations)

    private(set) var state: State = .off
    /// Spectrogram columns, oldest first. Each column is low → high frequency.
    private(set) var spectrogram: [[Float]] = []
    private(set) var wideSpectrum: [Float] = []
    private(set) var wideStartHz: Double = 15_000
    private(set) var wideStepHz: Double = 11.7
    private(set) var carrierDB: Float = -120
    private(set) var noiseDB: Float = -120
    private(set) var motion: Float = 0
    private(set) var events: [GestureEvent] = []
    private(set) var flashGesture: AcousticGesture?
    private(set) var lastActionMessage = ""
    private(set) var inputSampleRate: Double = 0

    static let maxColumns = 90

    // MARK: Settings

    var carrierHz: Double {
        didSet { settings.set(carrierHz: carrierHz); defaults.set(carrierHz, forKey: "acoustic.carrierHz") }
    }
    var volume: Double {
        didSet { settings.set(volume: Float(volume)); defaults.set(volume, forKey: "acoustic.volume") }
    }
    var sensitivity: Double {
        didSet { settings.set(sensitivity: Float(sensitivity)); defaults.set(sensitivity, forKey: "acoustic.sensitivity") }
    }
    /// Swaps left/right in case the mic sits on the other side of your hand.
    var flipSwipes: Bool {
        didSet { defaults.set(flipSwipes, forKey: "acoustic.flip") }
    }
    private(set) var actionMap: [AcousticGesture: AcousticAction] = [:]

    var isRunning: Bool { state == .running }

    @ObservationIgnored private let settings = AcousticSettings()
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private var flashTask: Task<Void, Never>?
    @ObservationIgnored private var resultsTask: Task<Void, Never>?
    @ObservationIgnored private var lastLog = Date.distantPast

    init() {
        let storedCarrier = defaults.double(forKey: "acoustic.carrierHz")
        carrierHz = storedCarrier > 0 ? storedCarrier : 20_000
        let storedVolume = defaults.double(forKey: "acoustic.volume")
        volume = storedVolume > 0 ? storedVolume : 0.55
        let storedSensitivity = defaults.double(forKey: "acoustic.sensitivity")
        sensitivity = storedSensitivity > 0 ? storedSensitivity : 1.3
        flipSwipes = defaults.bool(forKey: "acoustic.flip")
        for gesture in AcousticGesture.allCases {
            if let raw = defaults.string(forKey: "acoustic.action.\(gesture.rawValue)"),
               let action = AcousticAction(rawValue: raw) {
                actionMap[gesture] = action
            }
        }
        settings.set(carrierHz: carrierHz)
        settings.set(volume: Float(volume))
        settings.set(sensitivity: Float(sensitivity))
    }

    // MARK: Actions

    func action(for gesture: AcousticGesture) -> AcousticAction {
        actionMap[gesture] ?? .none
    }

    func setAction(_ action: AcousticAction, for gesture: AcousticGesture) {
        actionMap[gesture] = action
        defaults.set(action.rawValue, forKey: "acoustic.action.\(gesture.rawValue)")
    }

    // MARK: Lifecycle

    func start() async {
        guard state == .off || { if case .failed = state { true } else { false } }() else { return }
        state = .starting
        spectrogram.removeAll()

        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            state = .failed(String(localized: "Polyphony needs microphone access. Turn it on in System Settings › Privacy & Security › Microphone."))
            return
        }

        do {
            try startEngine()
            state = .running
        } catch {
            logger.error("Could not start acoustic sensing: \(error.localizedDescription, privacy: .public)")
            teardownEngine()
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        teardownEngine()
        flashTask?.cancel()
        flashGestureReset()
        if state != .off { state = .off }
    }

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate >= 44_100 else {
            throw AcousticError.sampleRateTooLow(inputFormat.sampleRate)
        }
        inputSampleRate = inputFormat.sampleRate

        // Speaker side: a continuous sine at the carrier frequency.
        let outputRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard let toneFormat = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 2) else {
            throw AcousticError.noOutput
        }
        let toneNode = Self.makeToneNode(format: toneFormat, settings: settings)
        engine.attach(toneNode)
        try engine.connectNode(toneNode, to: engine.mainMixerNode, format: toneFormat)

        // Microphone side: FFT every ~21 ms.
        let analyzer = SpectrumAnalyzer(sampleRate: inputFormat.sampleRate, settings: settings)
        let (results, continuation) = AsyncStream.makeStream(of: AnalysisResult.self)
        try Self.installTap(on: input, format: inputFormat, analyzer: analyzer, continuation: continuation)
        resultsTask = Task { [weak self] in
            for await result in results { self?.ingest(result) }
        }

        engine.prepare()
        try engine.start()
        self.engine = engine

        // Headphones plugged in, output device changed, etc.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleConfigurationChange() }
        }
        logger.info("Acoustic sensing started at \(inputFormat.sampleRate, privacy: .public) Hz")
    }

    private func teardownEngine() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        resultsTask?.cancel()
        resultsTask = nil
        engine?.stop()
        engine = nil
    }

    private func handleConfigurationChange() {
        guard isRunning else { return }
        logger.info("Audio configuration changed; restarting")
        teardownEngine()
        do {
            try startEngine()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: Audio plumbing (kept nonisolated so nothing main-actor runs on audio threads)

    private nonisolated static func makeToneNode(format: AVAudioFormat, settings: AcousticSettings) -> AVAudioSourceNode {
        let tone = ToneState()
        let sampleRate = format.sampleRate
        return AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList in
            let values = settings.values
            let increment = 2 * Double.pi * values.carrierHz / sampleRate
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for frame in 0..<Int(frameCount) {
                let sample = Float(sin(tone.phase)) * values.volume
                tone.phase += increment
                if tone.phase > 2 * Double.pi { tone.phase -= 2 * Double.pi }
                for buffer in buffers {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = sample
                }
            }
            return noErr
        }
    }

    private nonisolated static func installTap(
        on node: AVAudioInputNode,
        format: AVAudioFormat,
        analyzer: SpectrumAnalyzer,
        continuation: AsyncStream<AnalysisResult>.Continuation
    ) throws {
        try node.installAudioTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard case .float(let samples) = buffer.channelData(0) else { return }
            let result = samples.withUnsafeBufferPointer { analyzer.process($0) }
            if !result.frames.isEmpty || !result.gestures.isEmpty {
                continuation.yield(result)
            }
        }
    }

    // MARK: Results

    private func ingest(_ result: AnalysisResult) {
        guard isRunning else { return }

        spectrogram.append(contentsOf: result.frames.map(\.slice))
        if spectrogram.count > Self.maxColumns {
            spectrogram.removeFirst(spectrogram.count - Self.maxColumns)
        }

        if let last = result.frames.last {
            carrierDB = last.carrierDB
            noiseDB = last.noiseDB
            motion = last.motion
        }
        if let frame = result.frames.last(where: { $0.wide != nil }), let wide = frame.wide {
            wideSpectrum = wide
            wideStartHz = frame.wideStartHz
            wideStepHz = frame.wideStepHz
        }

        if Date.now.timeIntervalSince(lastLog) > 2 {
            lastLog = .now
            logger.info("carrier \(self.carrierDB, privacy: .public) dB, noise \(self.noiseDB, privacy: .public) dB, SNR \(self.carrierDB - self.noiseDB, privacy: .public) dB")
        }

        for event in result.gestures { handle(event) }
    }

    private func handle(_ raw: GestureEvent) {
        var gesture = raw.gesture
        if flipSwipes {
            if gesture == .swipeRight { gesture = .swipeLeft } else if gesture == .swipeLeft { gesture = .swipeRight }
        }
        events.insert(GestureEvent(gesture: gesture, date: raw.date), at: 0)
        if events.count > 20 { events.removeLast(events.count - 20) }
        logger.info("Gesture: \(gesture.rawValue, privacy: .public)")

        flashGesture = gesture
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { flashGestureReset() }
        }

        perform(action(for: gesture), for: gesture)
    }

    private func flashGestureReset() { flashGesture = nil }

    private func perform(_ action: AcousticAction, for gesture: AcousticGesture) {
        switch action {
        case .none:
            lastActionMessage = ""
        case .toggleFocusTimer:
            if FocusTimer.activeEndDate != nil {
                FocusTimer.stop()
                lastActionMessage = String(localized: "\(gesture.title): stopped the focus timer")
            } else {
                let minutes = Preferences.lastFocusMinutes
                Task { await FocusTimer.start(minutes: minutes) }
                lastActionMessage = String(localized: "\(gesture.title): started a \(minutes)-minute focus timer")
            }
        case .startCodingSession:
            let minutes = Preferences.lastFocusMinutes
            Task {
                do {
                    try await CodingSession.start(minutes: minutes)
                    lastActionMessage = String(localized: "\(gesture.title): coding session started")
                } catch {
                    lastActionMessage = error.localizedDescription
                }
            }
        }
    }
}

private enum AcousticError: LocalizedError {
    case sampleRateTooLow(Double)
    case noOutput

    var errorDescription: String? {
        switch self {
        case .sampleRateTooLow(let rate):
            String(localized: "The microphone only records at \(Int(rate)) Hz, which is too low to capture a near-ultrasonic tone.")
        case .noOutput:
            String(localized: "No audio output device was found.")
        }
    }
}
