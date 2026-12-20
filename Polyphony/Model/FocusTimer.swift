//
//  FocusTimer.swift
//  Polyphony
//

import Foundation
import UserNotifications

/// A focus timer that survives app relaunches: the end date is persisted and a
/// local notification fires when the session ends, even if Polyphony is quit.
nonisolated enum FocusTimer {
    static let minimumMinutes = 1
    static let maximumMinutes = 480

    private static let notificationID = "polyphony.focus.finished"

    /// The end of the running session, or `nil` when no session is active.
    static var activeEndDate: Date? {
        guard let end = Preferences.focusEndDate, end > .now else { return nil }
        return end
    }

    /// Starts (or restarts) the focus timer and schedules the completion alert.
    @discardableResult
    static func start(minutes: Int) async -> Date {
        let clamped = min(max(minutes, minimumMinutes), maximumMinutes)
        let endDate = Date.now.addingTimeInterval(TimeInterval(clamped * 60))
        Preferences.focusEndDate = endDate
        Preferences.lastFocusMinutes = clamped
        // Don't make callers (Siri, "Hey Polly") wait on the permission prompt.
        Task {
            await scheduleCompletionNotification(for: endDate, minutes: clamped)
        }
        return endDate
    }

    static func stop() {
        Preferences.focusEndDate = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [notificationID])
    }

    /// Asks for notification permission if the user hasn't decided yet.
    static func requestAuthorizationIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    private static func scheduleCompletionNotification(for endDate: Date, minutes: Int) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        await requestAuthorizationIfNeeded()

        // The session may have been stopped or replaced while the permission prompt was up.
        guard let saved = Preferences.focusEndDate,
              abs(saved.timeIntervalSince(endDate)) < 1, endDate > .now else { return }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "Focus session complete")
        content.body = String(localized: "Nice work! You focused for \(minutes) minutes. Time for a break.")
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: endDate.timeIntervalSinceNow, repeats: false)
        let request = UNNotificationRequest(identifier: notificationID, content: content, trigger: trigger)
        try? await center.add(request)
    }
}
