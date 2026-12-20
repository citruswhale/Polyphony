//
//  ContentView.swift
//  Polyphony
//
//  Created by Srinidhi Narendran on 17/12/2026.
//

import AppKit
import ServiceManagement
import SwiftUI

struct ContentView: View {
    @AppStorage(Preferences.Key.ide) private var ideRawValue: String = ""
    @AppStorage(Preferences.Key.projectName) private var projectName: String = ""
    @AppStorage(Preferences.Key.focusEndDate) private var focusEnd: Double = 0
    @AppStorage(Preferences.Key.lastFocusMinutes) private var focusMinutes: Int = 25

    @Environment(PollyListener.self) private var listener
    @State private var errorMessage: String?
    @State private var isStarting = false
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    private var selectedIDE: IDE? { IDE(rawValue: ideRawValue) }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Hey, I'm Poly 👋")
                        .font(.title2.bold())
                    Text("Say “Hey Polly, I'm starting my coding session” and I'll open your IDE and project, then start a focus timer. You can also ask Siri: “Hey Siri, Poly, I'm starting my coding session.”")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            Section {
                @Bindable var listener = listener
                Toggle("Listen for “Hey Polly”", isOn: $listener.isEnabled)
                LabeledContent("Status") {
                    listenerStatus
                }
                if !listener.lastHeard.isEmpty {
                    LabeledContent("Heard", value: "“\(listener.lastHeard)”")
                }
                if !listener.lastReply.isEmpty {
                    LabeledContent("Polly", value: listener.lastReply)
                }
                Toggle("Open Polyphony at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, newValue in
                        updateLoginItem(enabled: newValue)
                    }
            } header: {
                Text("Voice")
            } footer: {
                Text("Speech is recognized on your Mac and never recorded or sent anywhere. The microphone pauses while Polly is talking.")
                    .foregroundStyle(.secondary)
            }

            Section("IDE") {
                Picker("Your IDE", selection: ideSelection) {
                    Text("Not configured").tag(IDE?.none)
                    ForEach(IDE.allCases) { ide in
                        Text(ide.isInstalled ? ide.name : "\(ide.name) (not installed)")
                            .tag(IDE?.some(ide))
                    }
                }
            }

            Section {
                LabeledContent("Project") {
                    HStack {
                        Text(projectName.isEmpty ? "None" : projectName)
                            .foregroundStyle(projectName.isEmpty ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choose…", action: chooseProject)
                        if !projectName.isEmpty {
                            Button("Clear", role: .destructive) {
                                Preferences.clearProject()
                            }
                        }
                    }
                }
            } header: {
                Text("Project")
            } footer: {
                Text("Pick a project folder, .xcodeproj or .xcworkspace to open with your IDE. If none is chosen, only the IDE opens.")
                    .foregroundStyle(.secondary)
            }

            Section("Focus Timer") {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let end = Date(timeIntervalSince1970: focusEnd)
                    if end > context.date {
                        HStack {
                            Label {
                                Text(timerInterval: context.date...end, countsDown: true)
                                    .font(.title2.monospacedDigit())
                            } icon: {
                                Image(systemName: "timer")
                            }
                            Spacer()
                            Button("Stop", role: .destructive) {
                                FocusTimer.stop()
                            }
                        }
                    } else {
                        Stepper(
                            "Focus for \(focusMinutes) minutes",
                            value: $focusMinutes,
                            in: FocusTimer.minimumMinutes...FocusTimer.maximumMinutes,
                            step: 5
                        )
                    }
                }

                Button {
                    startSession()
                } label: {
                    Label("Start Coding Session", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isStarting)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .alert(
            "Polyphony",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var listenerStatus: some View {
        switch listener.state {
        case .off:
            Text("Off").foregroundStyle(.secondary)
        case .preparing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Getting ready…")
            }
        case .listening:
            Label("Listening", systemImage: "waveform")
                .foregroundStyle(.green)
        case .failed(let message):
            Text(message)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func updateLoginItem(enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = String(localized: "Couldn't update the login item: \(error.localizedDescription)")
            opensAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    /// Only accepts IDEs that are actually installed on this Mac.
    private var ideSelection: Binding<IDE?> {
        Binding(
            get: { selectedIDE },
            set: { newValue in
                guard let newValue else {
                    ideRawValue = ""
                    return
                }
                guard newValue.isInstalled else {
                    errorMessage = PolyphonyError.ideNotInstalled(newValue.name).errorDescription
                    return
                }
                ideRawValue = newValue.rawValue
            }
        )
    }

    private func chooseProject() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose the project to open when you start a coding session")
        panel.prompt = String(localized: "Choose")
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Preferences.setProject(url)
        } catch {
            errorMessage = String(localized: "Couldn't save the project: \(error.localizedDescription)")
        }
    }

    private func startSession() {
        isStarting = true
        let minutes = focusMinutes
        Task {
            defer { isStarting = false }
            do {
                try await CodingSession.start(minutes: minutes)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

#Preview {
    ContentView()
        .environment(PollyListener())
}
