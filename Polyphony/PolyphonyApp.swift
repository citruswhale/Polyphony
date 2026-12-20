//
//  PolyphonyApp.swift
//  Polyphony
//
//  Created by Srinidhi Narendran on 17/12/2026.
//

import SwiftUI
import UserNotifications

@main
struct PolyphonyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Polyphony", id: "main") {
            ContentView()
                .environment(appDelegate.listener)
        }
        .windowResizability(.contentSize)
        // Always show the window at launch and when the Dock icon is clicked,
        // even if it was closed last time (the app keeps running in the menu bar).
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)

        Window("Acoustic Lab", id: "acoustic") {
            AcousticLabView()
                .environment(appDelegate.sensor)
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        MenuBarExtra {
            MenuBarContent()
                .environment(appDelegate.listener)
        } label: {
            MenuBarLabel()
                .environment(appDelegate.listener)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Owned here (not by a view) so "Hey Polly" keeps working with the window closed.
    let listener = PollyListener()
    /// Experimental acoustic gesture sensing (see the Acoustic Lab window).
    let sensor = AcousticSensor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        listener.startIfEnabled()
    }

    func applicationWillTerminate(_ notification: Notification) {
        sensor.stop()
    }

    /// Keep running in the menu bar so Polly can still hear you.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Lets the "focus session complete" banner appear even while Polyphony is frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
