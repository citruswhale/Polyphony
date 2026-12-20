//
//  MenuBarContent.swift
//  Polyphony
//

import SwiftUI

/// Menu bar icon. Deliberately a plain image: live-updating content (like a
/// per-second countdown) in a MenuBarExtra label can lock up SwiftUI's
/// status-item updates at launch.
struct MenuBarLabel: View {
    @AppStorage(Preferences.Key.focusEndDate) private var focusEnd: Double = 0
    @Environment(PollyListener.self) private var listener
    @State private var isFocusing = false

    var body: some View {
        Image(systemName: symbolName)
            // Flip back to the normal icon when the session ends.
            .task(id: focusEnd) {
                let end = Date(timeIntervalSince1970: focusEnd)
                isFocusing = end > .now
                guard isFocusing else { return }
                try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
                isFocusing = false
            }
    }

    private var symbolName: String {
        if isFocusing { return "timer" }
        return listener.state == .listening ? "waveform" : "laptopcomputer"
    }
}

struct MenuBarContent: View {
    @AppStorage(Preferences.Key.focusEndDate) private var focusEnd: Double = 0
    @Environment(\.openWindow) private var openWindow
    @Environment(PollyListener.self) private var listener

    var body: some View {
        @Bindable var listener = listener
        Toggle("Listen for “Hey Polly”", isOn: $listener.isEnabled)
        Divider()
        if Date(timeIntervalSince1970: focusEnd) > .now {
            Text("Focusing until \(Date(timeIntervalSince1970: focusEnd), style: .time)")
            Button("Stop Focus Timer") {
                FocusTimer.stop()
            }
            Divider()
        }
        Button("Acoustic Lab (experimental)…") {
            openWindow(id: "acoustic")
            NSApp.activate()
        }
        Button("Open Polyphony") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Divider()
        Button("Quit Polyphony") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
