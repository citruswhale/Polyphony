//
//  Preferences.swift
//  Polyphony
//

import Foundation

/// Persistent user configuration, backed by `UserDefaults` so that both the
/// SwiftUI views (via `@AppStorage`) and App Intents read the same values.
nonisolated enum Preferences {
    enum Key {
        static let ide = "configuredIDE"
        static let projectBookmark = "projectBookmark"
        static let projectName = "projectName"
        static let focusEndDate = "focusEndDate"
        static let lastFocusMinutes = "lastFocusMinutes"
        static let listeningEnabled = "listeningEnabled"
    }

    private static var defaults: UserDefaults { .standard }

    // MARK: IDE

    static var ide: IDE? {
        get { defaults.string(forKey: Key.ide).flatMap(IDE.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: Key.ide) }
    }

    // MARK: Project

    /// Remembers a user-selected project using a security-scoped bookmark so the
    /// sandboxed app can hand it to the IDE on later launches.
    static func setProject(_ url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        defaults.set(bookmark, forKey: Key.projectBookmark)
        defaults.set(url.lastPathComponent, forKey: Key.projectName)
    }

    static func clearProject() {
        defaults.removeObject(forKey: Key.projectBookmark)
        defaults.removeObject(forKey: Key.projectName)
    }

    static var hasProject: Bool {
        defaults.data(forKey: Key.projectBookmark) != nil
    }

    /// Resolves the saved project bookmark. Returns `nil` when no project is set.
    /// Throws when a project was set but can no longer be resolved.
    static func resolveProjectURL() throws -> URL? {
        guard let bookmark = defaults.data(forKey: Key.projectBookmark) else { return nil }

        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmark,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            throw PolyphonyError.projectUnavailable
        }

        // Refresh stale bookmarks (e.g. after the project was moved).
        if isStale {
            try? setProject(url)
        }
        return url
    }

    // MARK: Focus timer

    static var focusEndDate: Date? {
        get {
            let interval = defaults.double(forKey: Key.focusEndDate)
            return interval > 0 ? Date(timeIntervalSince1970: interval) : nil
        }
        set { defaults.set(newValue?.timeIntervalSince1970 ?? 0, forKey: Key.focusEndDate) }
    }

    static var lastFocusMinutes: Int {
        get {
            let value = defaults.integer(forKey: Key.lastFocusMinutes)
            return value > 0 ? value : 25
        }
        set { defaults.set(newValue, forKey: Key.lastFocusMinutes) }
    }
}
