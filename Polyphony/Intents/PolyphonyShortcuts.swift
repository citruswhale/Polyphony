//
//  PolyphonyShortcuts.swift
//  Polyphony
//

import AppIntents

/// Siri phrases. Every phrase must contain `.applicationName`; "Poly" and
/// "Polly" are registered as alternative app names in Info.plist, so
/// "Hey Siri, Poly, I'm starting my coding session" works.
nonisolated struct PolyphonyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartCodingSessionIntent(),
            phrases: [
                "Hey \(.applicationName), I'm starting my coding session",
                "\(.applicationName), I'm starting my coding session",
                "I'm starting my coding session with \(.applicationName)",
                "Start my coding session in \(.applicationName)",
            ],
            shortTitle: "Start Coding Session",
            systemImageName: "laptopcomputer"
        )
        AppShortcut(
            intent: SetIDEIntent(),
            phrases: [
                "Okay \(.applicationName), set my IDE to \(\.$ide)",
                "\(.applicationName), set my IDE to \(\.$ide)",
                "Set my \(.applicationName) IDE to \(\.$ide)",
                "Set my IDE in \(.applicationName)",
            ],
            shortTitle: "Set IDE",
            systemImageName: "hammer"
        )
    }
}
