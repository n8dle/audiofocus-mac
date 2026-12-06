import AppKit
import SwiftUI

/// Control panel inside the status-bar menu, in the style of the MonitorControl, Ambilight and
/// SoundSticks apps: bold title with the on/off switch, then the settings.
struct MainPanel: View {
    /// Slider position past 60 minutes: resume no matter how long the interruption lasted.
    static let always = 61.0

    let engine: Engine
    let onToggle: (Bool) -> Void
    @State private var isOn: Bool
    @State private var minutes: Double
    @State private var resumeWhenPaused: Bool

    init(engine: Engine, onToggle: @escaping (Bool) -> Void) {
        self.engine = engine
        self.onToggle = onToggle
        _isOn = State(initialValue: engine.enabled)
        _minutes = State(initialValue: engine.resumeMinutes.map(Double.init) ?? Self.always)
        _resumeWhenPaused = State(initialValue: engine.resumeWhenPaused)
    }

    private var minutesText: String {
        minutes.rounded() >= Self.always ? "No limit" : "\(Int(minutes.rounded())) min"
    }

    var body: some View {
        // Spacing as in the SoundSticks panel: 8 pt under the title, 10 pt between rows,
        // ~5 pt from a slider's label to the slider, 12 pt before the Quit item.
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AudioFocus").font(.headline)
                Spacer()
                Toggle("", isOn: $isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .onChange(of: isOn) { _, on in onToggle(on) }
            }
            .padding(.bottom, -2)

            HStack(spacing: 8) {
                Text("Resume if new audio is shorter than").font(.callout)
                Spacer()
                Text(minutesText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(height: 18)
            .padding(.bottom, -5)
            // No `step`: with 61 steps the slider would draw a tick for each.
            Slider(value: $minutes, in: 1...Self.always)
                .onChange(of: minutes) { _, m in
                    let whole = Int(m.rounded())
                    engine.resumeMinutes = Double(whole) >= Self.always ? nil : whole
                }

            HStack {
                Text("Resume when new audio is paused").font(.callout)
                Spacer()
                Toggle("", isOn: $resumeWhenPaused)
                    .toggleStyle(.switch)
                    .controlSize(.small)  // a secondary option: smaller than the main switch
                    .labelsHidden()
                    .onChange(of: resumeWhenPaused) { _, on in engine.resumeWhenPaused = on }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 12)  // space before the Quit item (no separator)
        .frame(width: 300)
        // Controls use the system secondary label colour instead of the accent blue.
        .tint(Color(nsColor: .secondaryLabelColor))
    }
}
