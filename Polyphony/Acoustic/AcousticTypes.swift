//
//  AcousticTypes.swift
//  Polyphony
//
//  Shared value types for the acoustic gesture experiment.
//

import Foundation
import os

/// Gestures recognised from Doppler shifts of the reflected ultrasonic tone.
/// A hand moving toward the Mac shifts the echo up in frequency; moving away shifts it down.
nonisolated enum AcousticGesture: String, CaseIterable, Identifiable, Sendable {
    case push        // hand moves toward the Mac
    case pull        // hand moves away from the Mac
    case swipeRight  // toward, then away
    case swipeLeft   // away, then toward
    case wave        // repeated toward/away, like waving hello
    case snap        // finger snap or sharp tap
    case doubleSnap  // two snaps in quick succession

    var id: String { rawValue }

    var title: String {
        switch self {
        case .push: "Push toward Mac"
        case .pull: "Pull away"
        case .swipeRight: "Swipe right"
        case .swipeLeft: "Swipe left"
        case .wave: "Wave"
        case .snap: "Snap / tap"
        case .doubleSnap: "Double snap"
        }
    }

    var symbol: String {
        switch self {
        case .push: "arrow.up.forward.circle.fill"
        case .pull: "arrow.down.backward.circle.fill"
        case .swipeRight: "arrow.right.circle.fill"
        case .swipeLeft: "arrow.left.circle.fill"
        case .wave: "hand.wave.fill"
        case .snap: "bolt.circle.fill"
        case .doubleSnap: "bolt.horizontal.circle.fill"
        }
    }
}

/// What a gesture can trigger. Everything defaults to `.none` so a false
/// detection can never launch anything by surprise.
nonisolated enum AcousticAction: String, CaseIterable, Identifiable, Sendable {
    case none
    case toggleFocusTimer
    case startCodingSession

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "Do nothing"
        case .toggleFocusTimer: "Start / stop focus timer"
        case .startCodingSession: "Start coding session"
        }
    }
}

nonisolated struct GestureEvent: Identifiable, Sendable {
    let id = UUID()
    let gesture: AcousticGesture
    let date: Date
}

/// One analysed slice of microphone audio.
nonisolated struct AcousticFrame: Sendable {
    /// Power in dB for the bins around the carrier (low → high frequency).
    var slice: [Float]
    /// Wider spectrum (about 15–23 kHz) in dB; only present on some frames.
    var wide: [Float]?
    var wideStartHz: Double
    var wideStepHz: Double
    /// Strongest of the three bins at the carrier, in dB.
    var carrierDB: Float
    /// Median background level just below the carrier, in dB.
    var noiseDB: Float
    /// Sideband energy relative to the carrier (higher means more movement).
    var motion: Float
    /// -1 (moving away) … +1 (moving toward).
    var balance: Float
}

nonisolated struct AnalysisResult: Sendable {
    var frames: [AcousticFrame]
    var gestures: [GestureEvent]
}

/// Settings read by the real-time audio threads, guarded by a lock.
nonisolated final class AcousticSettings: @unchecked Sendable {
    struct Values: Sendable {
        // Defaults tuned from the first round of testing on a MacBook.
        var carrierHz: Double = 20_000
        var volume: Float = 0.55
        var sensitivity: Float = 1.3
    }

    private let lock = OSAllocatedUnfairLock(initialState: Values())

    var values: Values { lock.withLock { $0 } }
    func set(carrierHz: Double) { lock.withLock { $0.carrierHz = carrierHz } }
    func set(volume: Float) { lock.withLock { $0.volume = volume } }
    func set(sensitivity: Float) { lock.withLock { $0.sensitivity = sensitivity } }
}
