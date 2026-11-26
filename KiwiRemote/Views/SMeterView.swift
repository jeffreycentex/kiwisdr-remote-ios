import KiwiRemoteCore
import SwiftUI

/// S-meter bar (−127…−13 dBm), S-unit label, dBm value and an "OVL" badge
/// while the receiver's ADC is clipping.
struct SMeterView: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
        let dBm = radio.sMeterDBm
        let fraction = dBm.map { SMeter.fraction(dBm: $0) } ?? 0

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(radio.sMeterLabel)
                    .font(.headline.monospacedDigit())
                if radio.adcOverflow {
                    Text("OVL")
                        .font(.caption.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.red, in: Capsule())
                        .foregroundStyle(.white)
                        .accessibilityLabel("ADC overload")
                }
                Spacer()
                Text(Self.dBmText(dBm))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(.tertiarySystemFill))
                    Capsule()
                        .fill(barColor(dBm: dBm))
                        .frame(width: geometry.size.width * fraction)
                }
            }
            .frame(height: 8)
            .animation(.linear(duration: 0.1), value: fraction)
            .accessibilityHidden(true)

            if let rate = radio.sampleRate {
                Text(String(format: "%.3f Hz · buffer %.2f s", rate, radio.queuedAudioSeconds))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func dBmText(_ dBm: Double?) -> String {
        guard let dBm else { return "— dBm" }
        return "\(Int(dBm.rounded())) dBm"
    }

    private func barColor(dBm: Double?) -> Color {
        guard let dBm else { return .gray }
        return dBm >= -73 ? .orange : .green
    }
}
