import KiwiRemoteCore
import SwiftUI

/// Up to 15 Quick Tune buttons. Tapping tunes the frequency only (the mode
/// is kept), as on the desktop. Edit opens the Quick Tune editor.
struct QuickTuneGrid: View {
    @Environment(RadioController.self) private var radio
    @State private var showsEditor = false

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 8)]

    var body: some View {
        content
            .sheet(isPresented: $showsEditor) {
                QuickTuneEditorView()
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Quick Tune")
                    .font(.headline)
                Spacer()
                Button("Edit") { showsEditor = true }
                    .font(.subheadline)
            }
            if radio.presets.isEmpty {
                Text("No presets. Tap Edit to add some.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Array(radio.presets.prefix(QuickTuneFile.maxPresets))) { preset in
                    let isCurrent = abs(preset.frequencyKHz - radio.frequencyKHz) < 0.0005
                    Button {
                        radio.selectPreset(preset)
                    } label: {
                        VStack(spacing: 2) {
                            Text(preset.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Text(Self.shortKHz(preset.frequencyKHz))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(isCurrent ? Color.accentColor : Color.secondary)
                    .accessibilityLabel("\(preset.name), \(Self.shortKHz(preset.frequencyKHz)) kilohertz")
                }
            }
        }
    }

    /// "7074", "7074.5": no trailing zeros, no grouping.
    static func shortKHz(_ kHz: Double) -> String {
        FrequencyText.shortKHz(kHz)
    }
}
