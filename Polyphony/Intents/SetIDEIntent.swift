//
//  SetIDEIntent.swift
//  Polyphony
//

import AppIntents

/// "Hey Siri, Poly, set my IDE to Xcode."
struct SetIDEIntent: AppIntent {
    static let title: LocalizedStringResource = "Set IDE"
    static let description = IntentDescription(
        "Chooses which IDE Polyphony opens when you start a coding session.",
        categoryName: "Coding"
    )

    @Parameter(
        title: "IDE",
        requestDisambiguationDialog: "Which IDE would you like to use?"
    )
    var ide: IDE

    static var parameterSummary: some ParameterSummary {
        Summary("Set my IDE to \(\.$ide)")
    }

    init() {}

    init(ide: IDE) {
        self.ide = ide
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard ide.isInstalled else {
            throw PolyphonyError.ideNotInstalled(ide.name)
        }
        Preferences.ide = ide
        return .result(dialog: "Done! Your IDE is now set to \(ide.name).")
    }
}
