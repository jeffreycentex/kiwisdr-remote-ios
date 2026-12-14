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
    /// Readout size at the default Dynamic Type size; scales with it, and
    /// shrinks (minimumScaleFactor) when the pane is narrow.
    @ScaledMetric private var digitSize: CGFloat

    /// How far the readout may shrink to fit the width.
    private let minimumScaleFactor: CGFloat

    init(digitSize: CGFloat = 44, minimumScaleFactor: CGFloat = 0.5) {
        _digitSize = ScaledMetric(wrappedValue: digitSize, relativeTo: .largeTitle)
        self.minimumScaleFactor = minimumScaleFactor
    }

    var body: some View {
        VStack(spacing: 12) {
            if isEditing {
                editor
            } else {
                readout
            }
            if radio.frequencyRange != .standard {
                // Transverter or limited receiver: show the range subtly.
                Text("Range \(Self.rangeText(radio.frequencyRange))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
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
                    .minimumScaleFactor(minimumScaleFactor)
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
                Text("Enter \(Self.rangeText(radio.frequencyRange)), e.g. 7074.5 or 7.074 MHz.")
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

    static func rangeText(_ range: FrequencyRange) -> String {
        FrequencyText.range(range)
    }

    private func commit() {
        guard let kHz = FrequencyMath.parse(FrequencyText.normalizedDecimal(text), range: radio.frequencyRange) else {
            parseFailed = true
            return
        }
        radio.tune(kHz: kHz)
        endEditing()
    }
}
