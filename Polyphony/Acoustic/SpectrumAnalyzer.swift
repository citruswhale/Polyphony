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
    private let minBurstFrames = 4

    private var baseline: Float = 0
    private var warmup = 40
    private var burst: [Float] = []
    private var quiet = 0
    private var cooldown = 0

    init(frameInterval: Double) {
        quietFramesNeeded = max(1, Int(0.25 / frameInterval))
        maxBurstFrames = max(1, Int(2.5 / frameInterval))
        cooldownFrames = max(1, Int(0.5 / frameInterval))
    }

    mutating func update(motion: Float, balance: Float, sensitivity: Float) -> AcousticGesture? {
        if cooldown > 0 { cooldown -= 1 }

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

        let gesture: AcousticGesture?
        if first > 0.2, second < -0.2 {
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
