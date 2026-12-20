//
//  VoiceCommandParser.swift
//  Polyphony
//

import Foundation

/// Pure text-matching helpers that turn a transcription into a command.
/// Kept free of side effects so it's easy to reason about and test.
nonisolated enum VoiceCommandParser {
    enum Command: Equatable {
        /// "I'm starting my coding session" (optionally "…for 30 minutes").
        case startSession(minutes: Int?)
        /// "Set my IDE to Cursor". `spokenName` is nil when no IDE was said.
        case setIDE(spokenName: String?)
        /// "Stop my focus timer".
        case stopTimer
        case unknown
    }

    /// Ways the transcriber tends to spell "Polly" / "Poly".
    private static let wakeNames = ["polly", "poly", "pauly", "paulie", "pollie", "polli", "poli", "pollee", "pauli"]
    private static let wakeGreetings = ["hey", "hi", "hello", "ok", "okay"]

    /// Lowercases and strips punctuation so "Hey, Polly!" becomes "hey polly".
    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let cleaned = lowered.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(cleaned)
            .split(separator: " ")
            .joined(separator: " ")
    }

    /// If the text contains the wake word, returns whatever was said after it
    /// (possibly empty). Returns `nil` when the wake word wasn't spoken.
    static func textAfterWakeWord(in normalized: String) -> String? {
        let words = normalized.split(separator: " ").map(String.init)
        guard let index = words.firstIndex(where: { wakeNames.contains($0) }) else { return nil }

        // A bare "poly"/"polly" deep inside a sentence is likely not meant for
        // us. Accept it as the first or second word (the transcriber often
        // mishears "hey", e.g. "pay polly"), or right after a greeting.
        let isAddressed = index <= 1 || wakeGreetings.contains(words[index - 1])
        guard isAddressed else { return nil }

        return words[(index + 1)...].joined(separator: " ")
    }

    static func command(from normalized: String) -> Command {
        let words = Set(normalized.split(separator: " ").map(String.init))

        if words.contains("stop") || words.contains("end") || words.contains("cancel"),
           words.contains("timer") || words.contains("focus") || words.contains("session") {
            return .stopTimer
        }

        // The transcriber often hears "IDE" as "ID" or "I.D.E".
        if words.contains("ide") || words.contains("id") || words.contains("editor")
            || normalized.contains("i d e") {
            return .setIDE(spokenName: spokenIDEName(in: normalized))
        }

        if normalized.contains("coding session")
            || normalized.contains("start coding")
            || (words.contains("start") || words.contains("starting")) && words.contains("session") {
            return .startSession(minutes: minutes(in: normalized))
        }

        return .unknown
    }

    /// Extracts the IDE name from "set my ide to cursor" / "use cursor as my ide".
    static func spokenIDEName(in normalized: String) -> String? {
        if let range = normalized.range(of: " to ", options: .backwards) {
            let name = normalized[range.upperBound...].trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }
        if let range = normalized.range(of: "use ") {
            let remainder = normalized[range.upperBound...]
            let name = remainder
                .replacingOccurrences(of: " as my ide", with: "")
                .replacingOccurrences(of: " as my editor", with: "")
                .trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : name
        }
        return nil
    }

    static func isCancel(_ normalized: String) -> Bool {
        let words = Set(normalized.split(separator: " ").map(String.init))
        return !words.isDisjoint(with: ["cancel", "nevermind", "never", "stop", "nothing"])
    }

    // MARK: Durations

    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
        "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
        "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    /// Parses durations like "25 minutes", "twenty five", "an hour",
    /// "half an hour", "2 hours" and "an hour and a half" into minutes.
    static func minutes(in normalized: String) -> Int? {
        if normalized.contains("hour and a half") { return 90 }
        if normalized.contains("half an hour") || normalized.contains("half hour") { return 30 }

        let words = normalized.split(separator: " ").map(String.init)
        var value = words.lazy.compactMap { Int($0) }.first ?? spelledNumber(in: words)

        if value == nil, normalized.contains("an hour") || normalized.contains("a hour") {
            value = 1
        }
        guard var minutes = value else { return nil }

        let mentionsHours = words.contains("hour") || words.contains("hours")
        let mentionsMinutes = words.contains("minute") || words.contains("minutes") || words.contains("min")
        if mentionsHours && !mentionsMinutes {
            minutes *= 60
        }
        return minutes > 0 ? minutes : nil
    }

    /// Reads the first spelled-out number, e.g. "forty five" → 45.
    private static func spelledNumber(in words: [String]) -> Int? {
        for (index, word) in words.enumerated() {
            if let ten = tens[word] {
                if index + 1 < words.count, let unit = units[words[index + 1]], unit < 10 {
                    return ten + unit
                }
                return ten
            }
            if let unit = units[word] {
                return unit
            }
        }
        return nil
    }
}
