//
//  PolyphonyError.swift
//  Polyphony
//

import AppIntents
import Foundation

/// Errors surfaced both in the app UI and by Siri.
///
/// Conforming to `CustomLocalizedStringResourceConvertible` is what makes Siri
/// speak the message instead of a generic failure.
nonisolated enum PolyphonyError: Error, LocalizedError, CustomLocalizedStringResourceConvertible {
    /// The user hasn't chosen an IDE yet.
    case ideNotConfigured
    /// The configured IDE is no longer installed.
    case ideNotAvailable(String)
    /// The user tried to configure an IDE that isn't installed.
    case ideNotInstalled(String)
    /// The saved project can no longer be found or accessed.
    case projectUnavailable
    /// The IDE failed to launch.
    case launchFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .ideNotConfigured:
            "Hey, please configure your IDE first."
        case .ideNotAvailable(let name):
            "Hey, \(name) is not available."
        case .ideNotInstalled(let name):
            "Hey, \(name) is not available on your device."
        case .projectUnavailable:
            "Hey, I can't find your project anymore. Please choose it again in Polyphony."
        case .launchFailed(let name):
            "Hey, I couldn't open \(name)."
        }
    }

    var errorDescription: String? {
        String(localized: localizedStringResource)
    }
}
