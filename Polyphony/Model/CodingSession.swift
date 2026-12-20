//
//  CodingSession.swift
//  Polyphony
//

import AppKit

/// Shared "start my coding session" logic used by both Siri and the app UI.
nonisolated enum CodingSession {
    /// Returns the configured IDE, or throws if it's unset or no longer installed.
    static func validatedIDE() throws -> IDE {
        guard let ide = Preferences.ide else {
            throw PolyphonyError.ideNotConfigured
        }
        guard ide.isInstalled else {
            throw PolyphonyError.ideNotAvailable(ide.name)
        }
        return ide
    }

    /// Opens the IDE (with the project, if one is set) and starts the focus timer.
    @discardableResult
    static func start(minutes: Int) async throws -> Date {
        let ide = try validatedIDE()
        let project = try Preferences.resolveProjectURL()
        try await open(project: project, in: ide)
        return await FocusTimer.start(minutes: minutes)
    }

    private static func open(project: URL?, in ide: IDE) async throws {
        guard let appURL = ide.applicationURL else {
            throw PolyphonyError.ideNotAvailable(ide.name)
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true

        do {
            if let project {
                let accessing = project.startAccessingSecurityScopedResource()
                defer { if accessing { project.stopAccessingSecurityScopedResource() } }
                guard FileManager.default.fileExists(atPath: project.path(percentEncoded: false)) else {
                    throw PolyphonyError.projectUnavailable
                }
                _ = try await NSWorkspace.shared.open([project], withApplicationAt: appURL, configuration: configuration)
            } else {
                _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
            }
        } catch let error as PolyphonyError {
            throw error
        } catch {
            throw PolyphonyError.launchFailed(ide.name)
        }
    }
}
