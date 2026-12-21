//
//  SpectrumAnalyzer.swift
//  Polyphony
//
//  FFT analysis of the microphone signal plus a Doppler gesture detector.
//  Runs on the audio thread, so it avoids main-actor state entirely.
//

import Accelerate
import Foundation

nonisolated final class SpectrumAnalyzer: @unchecked Sendable {
    static let fftSize = 4096
    static let hop = 1024
    static let sliceHalfWidth = 40
    private static let half = fftSize / 2

    let sampleRate: Double
    private let settings: AcousticSettings
    private let setup: FFTSetup
    private let log2n = vDSP_Length(12)
    private let window: [Float]
    private var ring: [Float] = []
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var mags: [Float]
    private var detector: GestureDetector
    private var impulseDetector: ImpulseDetector
    /// Broadband energy (well below the tone) in the latest frame; snaps spike it.
    private var impulseEnergy: Float = 0
    private var frameIndex = 0
    private var lastNoiseDB: Float = -120

    init(sampleRate: Double, settings: AcousticSettings) {
        self.sampleRate = sampleRate
        self.settings = settings
        let n = Self.fftSize
        var hann = [Float](repeating: 0, count: n)
        vDSP_hann_window(&hann, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        window = hann
        windowed = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        mags = [Float](repeating: 0, count: n / 2)
        setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2))!
        detector = GestureDetector(frameInterval: Double(Self.hop) / sampleRate)
        impulseDetector = ImpulseDetector(frameInterval: Double(Self.hop) / sampleRate)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Feeds new microphone samples and returns any complete analysis frames.
    func process(_ input: UnsafeBufferPointer<Float>) -> AnalysisResult {
        ring.append(contentsOf: input)
        var frames: [AcousticFrame] = []
        var gestures: [GestureEvent] = []
        let values = settings.values

        while ring.count >= Self.fftSize {
            let frame = analyzeFrame(values: values)
            frames.append(frame)
            let impulse = impulseDetector.update(energy: impulseEnergy, sensitivity: values.sensitivity)
            if impulse.edge {
                // A snap smears energy across every pitch; don't mistake it for a hand movement.
                detector.discardBurst()
            }
            if let gesture = impulse.gesture {
                gestures.append(GestureEvent(gesture: gesture, date: .now))
            }
            if let gesture = detector.update(motion: frame.motion,
                                             balance: frame.balance,
                                             sensitivity: values.sensitivity) {
                gestures.append(GestureEvent(gesture: gesture, date: .now))
            }
            ring.removeFirst(Self.hop)
        }
        return AnalysisResult(frames: frames, gestures: gestures)
    }

    private func analyzeFrame(values: AcousticSettings.Values) -> AcousticFrame {
        let n = Self.fftSize
        let half = Self.half

        ring.withUnsafeBufferPointer { rp in
            windowed.withUnsafeMutableBufferPointer { wp in
                vDSP_vmul(rp.baseAddress!, 1, window, 1, wp.baseAddress!, 1, vDSP_Length(n))
            }
        }

        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                mags.withUnsafeMutableBufferPointer { mp in
                    vDSP_zvmags(&split, 1, mp.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }

        let binWidth = sampleRate / Double(n)
        let hw = Self.sliceHalfWidth
        // Keep the whole slice (and the ±34 bin sidebands) inside the spectrum.
        let cb = min(max(Int((values.carrierHz / binWidth).rounded()), hw + 2), half - hw - 2)
        let scale = Float(n * n)
        func dB(_ power: Float) -> Float { 10 * log10f(power / scale + 1e-12) }

        var slice = [Float]()
        slice.reserveCapacity(2 * hw + 1)
        for k in -hw...hw { slice.append(dB(mags[cb + k])) }

        // Total energy from 14 kHz up to 1.5 kHz below the tone: far from the tone, so
        // hand movement barely touches it, but snaps and taps light it up.
        let impulseLo = Int(14_000 / binWidth)
        let impulseHi = min(half, max(impulseLo + 20, Int((values.carrierHz - 1_500) / binWidth)))
        var broadband: Float = 0
        for i in impulseLo..<impulseHi { broadband += mags[i] }
        impulseEnergy = broadband

        let carrierPower = max(mags[cb - 1] + mags[cb] + mags[cb + 1], 1e-20)
        var up: Float = 0
        var down: Float = 0
        // Skip the 3 bins nearest the carrier (its own leakage); look 47–400 Hz out.
        for k in 4...34 {
            up += mags[cb + k]
            down += mags[cb - k]
        }
        let motion = (up + down) / carrierPower
        let balance = (up - down) / (up + down + 1e-20)

        frameIndex += 1
        var wide: [Float]?
        let lo = Int(15_000 / binWidth)
        let hi = min(half - 1, Int(23_000 / binWidth))
        if frameIndex % 4 == 0 {
            if lo < hi { wide = (lo...hi).map { dB(mags[$0]) } }
            // Background level: median of the bins 1–2.5 kHz below the carrier.
            let nLo = max(0, cb - Int(2_500 / binWidth))
            let nHi = max(nLo + 1, cb - Int(1_000 / binWidth))
            var background = (nLo..<nHi).map { dB(mags[$0]) }
            background.sort()
            lastNoiseDB = background[background.count / 2]
        }

        return AcousticFrame(
            slice: slice,
            wide: wide,
            wideStartHz: Double(lo) * binWidth,
            wideStepHz: binWidth,
            carrierDB: dB(max(mags[cb - 1], mags[cb], mags[cb + 1])),
            noiseDB: lastNoiseDB,
            motion: motion,
            balance: balance
        )
    }
}

/// Turns the stream of (motion, balance) readings into discrete gestures.
///
/// A gesture is a burst of sideband energy. Its direction comes from the sign
/// of `balance` (up-shift = approaching) in the first and second half of the burst.
nonisolated struct GestureDetector {
    private let quietFramesNeeded: Int
    private let maxBurstFrames: Int
    private let cooldownFrames: Int
    private let holdoffFrames: Int
    private let minBurstFrames = 4
    private var holdoff = 0

    private var baseline: Float = 0
    private var warmup = 40
    private var burst: [Float] = []
    private var quiet = 0
    private var cooldown = 0

    init(frameInterval: Double) {
        quietFramesNeeded = max(1, Int(0.25 / frameInterval))
        maxBurstFrames = max(1, Int(4.0 / frameInterval))
        holdoffFrames = max(1, Int(0.25 / frameInterval))
        cooldownFrames = max(1, Int(0.5 / frameInterval))
    }

    /// Throws away the movement in progress (used when a snap is heard).
    mutating func discardBurst() {
        burst.removeAll()
        quiet = 0
        holdoff = holdoffFrames
    }

    mutating func update(motion: Float, balance: Float, sensitivity: Float) -> AcousticGesture? {
        if cooldown > 0 { cooldown -= 1 }
        if holdoff > 0 { holdoff -= 1; return nil }

        // Learn the room's background level before detecting anything.
        if warmup > 0 {
            warmup -= 1
            baseline = baseline == 0 ? motion : baseline * 0.9 + motion * 0.1
            return nil
        }

        let threshold = max(baseline * (4 / max(sensitivity, 0.1)), 1e-8)

        if motion > threshold {
            burst.append(balance)
            quiet = 0
            if burst.count > maxBurstFrames {
                // Sustained noise (music, fan): adapt instead of firing.
                baseline = max(baseline, motion)
                burst.removeAll()
            }
            return nil
        }

        guard !burst.isEmpty else {
            baseline += 0.02 * (motion - baseline)
            return nil
        }

        quiet += 1
        guard quiet >= quietFramesNeeded else { return nil }

        let samples = burst
        burst.removeAll()
        quiet = 0
        guard samples.count >= minBurstFrames, cooldown == 0 else { return nil }

        let mid = samples.count / 2
        let first = samples[..<mid].reduce(0, +) / Float(max(mid, 1))
        let second = samples[mid...].reduce(0, +) / Float(max(samples.count - mid, 1))
        let overall = samples.reduce(0, +) / Float(samples.count)

        // Count how often the direction flips: a wave flips several times, a swipe once.
        var flips = 0
        var lastSign = 0
        for value in samples {
            let sign = value > 0.25 ? 1 : (value < -0.25 ? -1 : 0)
            guard sign != 0 else { continue }
            if lastSign != 0, sign != lastSign { flips += 1 }
            lastSign = sign
        }

        let gesture: AcousticGesture?
        if flips >= 3, samples.count >= 12 {
            gesture = .wave
        } else if first > 0.2, second < -0.2 {
            gesture = .swipeRight
        } else if first < -0.2, second > 0.2 {
            gesture = .swipeLeft
        } else if overall > 0.35 {
            gesture = .push
        } else if overall < -0.35 {
            gesture = .pull
        } else {
            gesture = nil
        }
        if gesture != nil { cooldown = cooldownFrames }
        return gesture
    }
}

/// Detects finger snaps and sharp taps as sudden spikes in broadband energy.
///
/// A spike shows up in several consecutive (overlapping) frames, so only its
/// rising edge counts. Two edges within 0.6 s make a double snap; a lone
/// edge is reported as a single snap once that window has passed.
nonisolated struct ImpulseDetector {
    private let doubleWindowFrames: Int
    private let stuckFrames: Int
    private var baseline: Float = 0
    private var warmup = 40
    private var armed = true
    private var disarmedFrames = 0
    private var framesSinceFirstSnap: Int?

    init(frameInterval: Double) {
        doubleWindowFrames = max(1, Int(0.6 / frameInterval))
        stuckFrames = max(1, Int(2.0 / frameInterval))
    }

    mutating func update(energy: Float, sensitivity: Float) -> (edge: Bool, gesture: AcousticGesture?) {
        if warmup > 0 {
            warmup -= 1
            baseline = baseline == 0 ? energy : baseline * 0.9 + energy * 0.1
            return (false, nil)
        }

        let threshold = max(6, 13 / max(sensitivity, 0.1))
        let ratio = energy / max(baseline, 1e-20)
        var edge = false
        var gesture: AcousticGesture?

        if let frames = framesSinceFirstSnap { framesSinceFirstSnap = frames + 1 }

        if armed, ratio > threshold {
            armed = false
            disarmedFrames = 0
            edge = true
            if framesSinceFirstSnap != nil {
                gesture = .doubleSnap
                framesSinceFirstSnap = nil
            } else {
                framesSinceFirstSnap = 0
            }
        } else if !armed {
            disarmedFrames += 1
            if ratio < threshold * 0.5 || disarmedFrames > stuckFrames {
                // Re-arm once things calm down, or adapt to sustained loud noise.
                if disarmedFrames > stuckFrames { baseline = energy }
                armed = true
            }
        } else if ratio < threshold * 0.5 {
            baseline += 0.02 * (energy - baseline)
        }

        if gesture == nil, let frames = framesSinceFirstSnap, frames > doubleWindowFrames {
            gesture = .snap
            framesSinceFirstSnap = nil
        }
        return (edge, gesture)
    }
}
