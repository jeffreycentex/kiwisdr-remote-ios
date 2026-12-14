import KiwiRemoteCore
import SwiftUI

/// Compact on/off row for the DSP features, with a button for the full DSP
/// sheet (gate, threshold, filter frequencies). Used in the iPhone Duo
/// controls pane. Changes go through `RadioController.updateDSP(_:)`, the
/// same path as the DSP sheet.
struct DSPQuickToggles: View {
    /// Opens the full DSP sheet.
    let onShowAll: () -> Void

    @Environment(RadioController.self) private var radio

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("DSP")
                    .font(.headline)
                Spacer()
                Button("All settings", action: onShowAll)
                    .font(.subheadline)
            }
            LazyVGrid(columns: columns, spacing: 8) {
                toggle("Blanker", systemImage: "waveform.path", keyPath: \.noiseBlanker)
                toggle("Noise red.", systemImage: "waveform.badge.minus", keyPath: \.noiseReduction)
                toggle("Auto notch", systemImage: "line.3.horizontal.decrease", keyPath: \.autoNotch)
                toggle("Bandpass", systemImage: "slider.horizontal.below.rectangle", keyPath: \.bandpassEnabled)
                toggle("Notch", systemImage: "scissors", keyPath: \.notchEnabled)
            }
        }
    }

    private func toggle(_ title: String, systemImage: String,
                        keyPath: WritableKeyPath<DSPSettings, Bool>) -> some View {
        Toggle(isOn: radio.dspBinding(keyPath)) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
        }
        .toggleStyle(.button)
        .buttonStyle(.bordered)
    }
}

extension RadioController {
    /// A binding to one DSP field that writes through `updateDSP(_:)`
    /// (saved, applied locally, sent to the Kiwi). Shared by the DSP sheet
    /// and the quick toggles.
    func dspBinding<Value>(_ keyPath: WritableKeyPath<DSPSettings, Value>) -> Binding<Value> {
        Binding(
            get: { self.dsp[keyPath: keyPath] },
            set: { newValue in
                var dsp = self.dsp
                dsp[keyPath: keyPath] = newValue
                self.updateDSP(dsp)
            }
        )
    }
}
