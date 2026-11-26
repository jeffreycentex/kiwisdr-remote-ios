import KiwiRemoteCore
import SwiftUI

/// Up to 15 Quick Tune buttons. Tapping tunes the frequency only (the mode
/// is kept), as on the desktop. Editing comes in Phase 2.
struct QuickTuneGrid: View {
    @Environment(RadioController.self) private var radio

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quick Tune")
                .font(.headline)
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
        var text = String(format: "%.3f", kHz)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
