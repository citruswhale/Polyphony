//
//  IDE.swift
//  Polyphony
//

import AppIntents
import AppKit

/// The development environments Polyphony knows how to launch.
///
/// Raw values are persisted (UserDefaults and saved Shortcuts), so never rename
/// or remove an existing case — only append new ones.
nonisolated enum IDE: String, AppEnum, CaseIterable, Identifiable, Sendable {
    case xcode
    case visualStudioCode
    case cursor
    case intelliJ
    case androidStudio
    case pyCharm
    case webStorm
    case sublimeText
    case nova
    case zed
    case windsurf

    var id: String { rawValue }

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: "IDE",
        synonyms: ["Editor", "Code Editor"]
    )

    static let caseDisplayRepresentations: [IDE: DisplayRepresentation] = [
        .xcode: DisplayRepresentation(title: "Xcode"),
        .visualStudioCode: DisplayRepresentation(title: "Visual Studio Code", synonyms: ["VS Code", "Code"]),
        .cursor: DisplayRepresentation(title: "Cursor"),
        .intelliJ: DisplayRepresentation(title: "IntelliJ IDEA", synonyms: ["IntelliJ"]),
        .androidStudio: DisplayRepresentation(title: "Android Studio"),
        .pyCharm: DisplayRepresentation(title: "PyCharm"),
        .webStorm: DisplayRepresentation(title: "WebStorm"),
        .sublimeText: DisplayRepresentation(title: "Sublime Text", synonyms: ["Sublime"]),
        .nova: DisplayRepresentation(title: "Nova"),
        .zed: DisplayRepresentation(title: "Zed"),
        .windsurf: DisplayRepresentation(title: "Windsurf"),
    ]

    /// Human-readable name used in the UI and in spoken dialogs.
    var name: String {
        switch self {
        case .xcode: "Xcode"
        case .visualStudioCode: "Visual Studio Code"
        case .cursor: "Cursor"
        case .intelliJ: "IntelliJ IDEA"
        case .androidStudio: "Android Studio"
        case .pyCharm: "PyCharm"
        case .webStorm: "WebStorm"
        case .sublimeText: "Sublime Text"
        case .nova: "Nova"
        case .zed: "Zed"
        case .windsurf: "Windsurf"
        }
    }

    /// Bundle identifiers to look for, in order of preference.
    private var bundleIdentifiers: [String] {
        switch self {
        case .xcode: ["com.apple.dt.Xcode"]
        case .visualStudioCode: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"]
        case .cursor: ["com.todesktop.230313mzl4w4u92"]
        case .intelliJ: ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"]
        case .androidStudio: ["com.google.android.studio"]
        case .pyCharm: ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"]
        case .webStorm: ["com.jetbrains.WebStorm"]
        case .sublimeText: ["com.sublimetext.4", "com.sublimetext.3"]
        case .nova: ["com.panic.Nova"]
        case .zed: ["dev.zed.Zed"]
        case .windsurf: ["com.exafunction.windsurf"]
        }
    }

    /// Location of the installed application, or `nil` when it isn't installed.
    var applicationURL: URL? {
        bundleIdentifiers.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
    }

    var isInstalled: Bool { applicationURL != nil }

    // MARK: Voice matching

    /// How the speech transcriber may spell each IDE's name (lowercase, no punctuation).
    private var spokenAliases: [String] {
        switch self {
        case .xcode: ["xcode", "x code", "ex code", "xcodes"]
        case .visualStudioCode: ["visual studio code", "vs code", "vscode", "v s code", "visual studio"]
        case .cursor: ["cursor"]
        case .intelliJ: ["intellij", "intelli j", "intellij idea", "intel j", "intel lj"]
        case .androidStudio: ["android studio"]
        case .pyCharm: ["pycharm", "py charm", "pie charm", "pi charm"]
        case .webStorm: ["webstorm", "web storm"]
        case .sublimeText: ["sublime text", "sublime"]
        case .nova: ["nova"]
        case .zed: ["zed", "zedd", "zet"]
        case .windsurf: ["windsurf", "wind surf"]
        }
    }

    /// Finds the IDE mentioned in a normalized transcription, if any.
    static func match(spoken normalized: String) -> IDE? {
        let padded = " \(normalized) "
        return allCases.first { ide in
            ide.spokenAliases.contains { padded.contains(" \($0) ") }
        }
    }
}
