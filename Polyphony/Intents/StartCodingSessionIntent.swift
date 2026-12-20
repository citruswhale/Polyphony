//
//  StartCodingSessionIntent.swift
//  Polyphony
//

import AppIntents

/// "Hey Siri, Poly, I'm starting my coding session."
///
/// Validates the IDE first, then asks how long to focus, then opens the IDE and
/// project and starts the timer.
struct StartCodingSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Coding Session"
    static let description = IntentDescription(
        "Opens your IDE and project, then starts a focus timer.",
        categoryName: "Coding"
    )

    @Parameter(
        title: "Focus Minutes",
        description: "How long the focus timer should run.",
        inclusiveRange: (1, 480)
    )
    var minutes: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Start a coding session and focus for \(\.$minutes) minutes")
    }

    init() {}

    init(minutes: Int) {
        self.minutes = minutes
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Check the IDE before asking for a duration, so an unconfigured or
        // missing IDE is reported straight away.
        let ide = try CodingSession.validatedIDE()

        let minutes: Int
        if let provided = self.minutes {
            minutes = provided
        } else {
            minutes = try await $minutes.requestValue("How many minutes would you like to focus for?")
        }

        // Side effects happen last, after all user input has been collected.
        try await CodingSession.start(minutes: minutes)

        return .result(dialog: "You're all set! \(ide.name) is open and your \(minutes)-minute focus timer has started. Happy coding!")
    }
}
