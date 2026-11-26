import KiwiRemoteCore
import SwiftUI

/// Large frequency readout (tap to type a value), − / + step buttons and the
/// tuning-step menu.
struct FrequencyDisplay: View {
    @Environment(RadioController.self) private var radio
    @State private var isEditing = false
    @State private var text = ""
    @State private var parseFailed = false
    @State private var stepCount = 0
    @FocusState private var fieldFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var digitSize: CGFloat = 44

    var body: some View {
        VStack(spacing: 12) {
            if isEditing {
                editor
            } else {
                readout
            }
            stepControls
        }
        .sensoryFeedback(.selection, trigger: stepCount)
    }

    private var readout: some View {
        Button(action: beginEditing) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(FrequencyMath.display(kHz: radio.frequencyKHz))
                    .font(.system(size: digitSize, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                Text("kHz")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Frequency \(FrequencyMath.display(kHz: radio.frequencyKHz)) kilohertz")
        .accessibilityHint("Double-tap to type a frequency")
    }

    private var editor: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("Frequency in kHz", text: $text)
                    .keyboardType(.decimalPad)
                    .font(.system(.title, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .onSubmit(commit)
                    .onAppear {
                        // Focus after the field is in the hierarchy, not in
                        // the same update that inserts it.
                        Task { @MainActor in fieldFocused = true }
                    }
                Button("Cancel", action: endEditing)
                    .buttonStyle(.bordered)
                Button("Set", action: commit)
                    .buttonStyle(.borderedProminent)
            }
            if parseFailed {
                Text("Enter 1–32,000 kHz, e.g. 7074.5 or 7.074 MHz.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private var stepControls: some View {
        HStack(spacing: 12) {
            Button {
                radio.step(direction: -1)
                stepCount += 1
            } label: {
                Image(systemName: "minus")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel("Down \(radio.tuningStep.label)")

            Menu {
                Picker("Tuning step", selection: stepBinding) {
                    ForEach(TuningStep.allCases) { step in
                        Text(step.label).tag(step)
                    }
                }
            } label: {
                Label(radio.tuningStep.label, systemImage: "ruler")
                    .lineLimit(1)
                    .frame(minWidth: 96, minHeight: 32)
            }
            .accessibilityLabel("Tuning step \(radio.tuningStep.label)")

            Button {
                radio.step(direction: 1)
                stepCount += 1
            } label: {
                Image(systemName: "plus")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel("Up \(radio.tuningStep.label)")
        }
        .buttonStyle(.bordered)
        .font(.title3)
    }

    private var stepBinding: Binding<TuningStep> {
        Binding(
            get: { radio.tuningStep },
            set: { radio.setTuningStep($0) }
        )
    }

    private func beginEditing() {
        text = ""
        parseFailed = false
        isEditing = true
    }

    private func endEditing() {
        fieldFocused = false
        isEditing = false
        parseFailed = false
    }

    /// The decimal pad shows "," in comma-decimal locales. FrequencyMath.parse
    /// reads "," as a thousands separator, so treat a lone comma as the
    /// decimal point there ("7074,5" → "7074.5"). Text that already has a "."
    /// ("7,074.5") or more than one comma ("10,000,000 Hz") is left alone.
    static func normalizedDecimal(_ text: String) -> String {
        guard Locale.current.decimalSeparator == ",",
              !text.contains("."),
              text.filter({ $0 == "," }).count == 1 else { return text }
        return text.replacingOccurrences(of: ",", with: ".")
    }

    private func commit() {
        guard let kHz = FrequencyMath.parse(Self.normalizedDecimal(text)) else {
            parseFailed = true
            return
        }
        radio.tune(kHz: kHz)
        endEditing()
    }
}
