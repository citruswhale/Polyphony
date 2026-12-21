//
//  AcousticLabView.swift
//  Polyphony
//

import SwiftUI

/// Experimental window: shows what the microphone "hears" of the ultrasonic
/// tone, so you can watch your hand disturb it in real time.
struct AcousticLabView: View {
    @Environment(AcousticSensor.self) private var sensor

    var body: some View {
        @Bindable var sensor = sensor

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                toneCheck
                gestureSection
                waterfallSection
                spectrumSection
                controls(sensor: $sensor)
                actionsSection
            }
            .padding(20)
        }
        .frame(minWidth: 720, minHeight: 800)
        // Never leave an inaudible tone playing after the window is gone.
        .onDisappear { sensor.stop() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Acoustic Lab").font(.title.bold())
                Text("Experimental. Polyphony plays a quiet, near-ultrasonic tone and listens to its echo. Waving a hand near your Mac shifts the echo's pitch.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button {
                if sensor.isRunning {
                    sensor.stop()
                } else {
                    Task { await sensor.start() }
                }
            } label: {
                switch sensor.state {
                case .running: Label("Stop", systemImage: "stop.fill")
                case .starting: Label("Starting…", systemImage: "hourglass")
                default: Label("Start sensing", systemImage: "waveform.badge.magnifyingglass")
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(sensor.state == .starting)
        }
    }

    // MARK: Step 1 — can this Mac do it?

    private var toneCheck: some View {
        let snr = sensor.carrierDB - sensor.noiseDB
        let verdict: (text: String, color: Color, icon: String) = {
            if case .failed(let message) = sensor.state { return (message, .red, "xmark.octagon.fill") }
            guard sensor.isRunning else { return ("Press Start sensing to test your Mac's speaker and microphone.", .secondary, "questionmark.circle") }
            if snr > 25 { return ("Tone detected clearly. Your Mac can do this.", .green, "checkmark.seal.fill") }
            if snr > 12 { return ("Tone is weak. Try a lower frequency or raise the volume.", .orange, "exclamationmark.triangle.fill") }
            return ("Tone not detected. Try 17–18 kHz, raise the volume, or move away from the speaker.", .red, "xmark.circle.fill")
        }()

        return GroupBox("Step 1: does your Mac reproduce the tone?") {
            HStack(spacing: 12) {
                Image(systemName: verdict.icon).font(.title).foregroundStyle(verdict.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verdict.text).foregroundStyle(verdict.color == .secondary ? Color.secondary : Color.primary)
                    if sensor.isRunning {
                        Text("Tone \(Int(sensor.carrierDB)) dB · background \(Int(sensor.noiseDB)) dB · signal-to-noise \(Int(snr)) dB · mic \(Int(sensor.inputSampleRate)) Hz")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(6)
        }
    }

    // MARK: Controls

    private func controls(sensor: Bindable<AcousticSensor>) -> some View {
        GroupBox("Tuning") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Tone frequency")
                    Slider(value: sensor.carrierHz, in: 16_000...21_000, step: 100)
                    Text("\(Int(sensor.wrappedValue.carrierHz)) Hz").monospacedDigit().frame(width: 80, alignment: .trailing)
                }
                GridRow {
                    Text("Tone volume")
                    Slider(value: sensor.volume, in: 0.05...1.0)
                    Text("\(Int(sensor.wrappedValue.volume * 100))%").monospacedDigit().frame(width: 80, alignment: .trailing)
                }
                GridRow {
                    Text("Sensitivity")
                    Slider(value: sensor.sensitivity, in: 0.5...3.0)
                    Text(String(format: "%.1f×", sensor.wrappedValue.sensitivity)).monospacedDigit().frame(width: 80, alignment: .trailing)
                }
                GridRow {
                    Text("Swipe direction")
                    Toggle("Flip left and right", isOn: sensor.flipSwipes)
                    Color.clear.frame(width: 80, height: 1)
                }
            }
            .padding(6)
        }
    }

    // MARK: Visualisations

    private var spectrumSection: some View {
        GroupBox("Live spectrum (what the microphone hears near the tone)") {
            Canvas { context, size in
                let values = sensor.wideSpectrum
                guard values.count > 1 else { return }
                let span = sensor.wideStepHz * Double(values.count - 1)

                var path = Path()
                for (index, db) in values.enumerated() {
                    let x = size.width * CGFloat(index) / CGFloat(values.count - 1)
                    let t = min(max((Double(db) + 110) / 90, 0), 1)
                    let y = size.height * (1 - CGFloat(t))
                    if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                context.stroke(path, with: .color(.cyan), lineWidth: 1.5)

                // Marker where the tone should be.
                let carrierX = size.width * CGFloat((sensor.carrierHz - sensor.wideStartHz) / span)
                var marker = Path()
                marker.move(to: CGPoint(x: carrierX, y: 0))
                marker.addLine(to: CGPoint(x: carrierX, y: size.height))
                context.stroke(marker, with: .color(.red.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
            .frame(height: 140)
            .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("15 kHz"); Spacer(); Text("red line = your tone"); Spacer(); Text("23 kHz")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var waterfallSection: some View {
        GroupBox("Echo waterfall (time → right, pitch ↑ up). Wave your hand and watch it bend.") {
            Canvas { context, size in
                let columns = sensor.spectrogram
                guard !columns.isEmpty else { return }
                let rows = columns[0].count
                let cellWidth = size.width / CGFloat(AcousticSensor.maxColumns)
                let cellHeight = size.height / CGFloat(rows)
                let offset = AcousticSensor.maxColumns - columns.count

                for (x, column) in columns.enumerated() {
                    for (y, db) in column.enumerated() {
                        let t = min(max((Double(db) + 105) / 70, 0), 1)
                        let rect = CGRect(
                            x: CGFloat(x + offset) * cellWidth,
                            y: size.height - CGFloat(y + 1) * cellHeight,
                            width: cellWidth + 0.5,
                            height: cellHeight + 0.5
                        )
                        context.fill(Path(rect), with: .color(Color(hue: 0.72 - 0.72 * t, saturation: 1, brightness: 0.15 + 0.85 * t)))
                    }
                }
            }
            .frame(height: 200)
            .background(Color.black, in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .trailing) {
                VStack {
                    Text("toward").font(.caption2); Spacer(); Text("tone").font(.caption2); Spacer(); Text("away").font(.caption2)
                }
                .foregroundStyle(.white.opacity(0.6))
                .padding(6)
            }
            ProgressView(value: motionMeter) { Text("Movement").font(.caption) }
        }
    }

    /// Log-scaled movement meter (about 1e-8 … 1e-2 of the tone's strength).
    private var motionMeter: Double {
        guard sensor.motion > 0 else { return 0 }
        return min(max((Double(log10(sensor.motion)) + 8) / 6, 0), 1)
    }

    // MARK: Gestures & actions

    private var gestureSection: some View {
        GroupBox("Detected gestures") {
            HStack(alignment: .top, spacing: 20) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.12))
                    if let gesture = sensor.flashGesture {
                        VStack(spacing: 6) {
                            Image(systemName: gesture.symbol).font(.system(size: 54)).foregroundStyle(.tint)
                            Text(gesture.title).font(.headline)
                        }
                        .transition(.scale.combined(with: .opacity))
                    } else {
                        Text("Try a gesture").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 190, height: 130)
                .animation(.spring(duration: 0.25), value: sensor.flashGesture)

                VStack(alignment: .leading, spacing: 4) {
                    if sensor.events.isEmpty {
                        Text("Try: swipe or wave a hand over the keyboard (20–40 cm up), push toward the screen, or snap your fingers. Works best near the speakers by the hinge, in a quiet room.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sensor.events.prefix(5)) { event in
                        Label {
                            HStack(spacing: 6) {
                                Text(event.gesture.title)
                                Text(event.date, style: .time).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: event.gesture.symbol)
                        }
                    }
                }
                Spacer()
            }
            .padding(6)
        }
    }

    private var actionsSection: some View {
        GroupBox("Gesture actions") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(AcousticGesture.allCases) { gesture in
                    Picker(gesture.title, selection: Binding(
                        get: { sensor.action(for: gesture) },
                        set: { sensor.setAction($0, for: gesture) }
                    )) {
                        ForEach(AcousticAction.allCases) { Text($0.title).tag($0) }
                    }
                }
                if !sensor.lastActionMessage.isEmpty {
                    Text(sensor.lastActionMessage).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(6)
        }
    }
}

#Preview {
    AcousticLabView().environment(AcousticSensor())
}
