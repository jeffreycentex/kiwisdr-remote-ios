import KiwiRemoteCore
import SwiftUI

/// Receiver-side DSP (noise blanker, noise reduction, auto notch) and the
/// local audio filters (bandpass, manual notch). Changes apply live.
struct DSPView: View {
    @Environment(RadioController.self) private var radio
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                receiverSection
                localSection
            }
            .navigationTitle("DSP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: Receiver (Kiwi)

    private var receiverSection: some View {
        Section {
            Toggle("Noise blanker", isOn: binding(\.noiseBlanker))
            if radio.dsp.noiseBlanker {
                Stepper(value: binding(\.noiseBlankerGateMicroseconds), in: 100...5000, step: 50) {
                    LabeledContent("Gate", value: "\(radio.dsp.noiseBlankerGateMicroseconds) µs")
                }
                VStack(alignment: .leading) {
                    LabeledContent("Threshold", value: "\(radio.dsp.noiseBlankerThreshold) %")
                    Slider(value: thresholdBinding, in: 0...100, step: 1) {
                        Text("Threshold")
                    }
                }
            }
            Toggle("Noise reduction", isOn: binding(\.noiseReduction))
            Toggle("Auto notch", isOn: binding(\.autoNotch))
        } header: {
            Text("Receiver")
        } footer: {
            Text("Processed on the Kiwi, so these also affect what is recorded. Applied when you connect and sent live while connected.")
        }
    }

    // MARK: Local (this iPhone)

    /// Upper limit of the local filters: Nyquist − 50 Hz (as EQMath).
    private var nyquist: Double {
        max((radio.sampleRate ?? 12_000) / 2 - 50, 1_000)
    }

    private var localSection: some View {
        let nyquist = self.nyquist
        // What AudioOutput actually applies (EQMath clamps the same way).
        let applied = EQMath.clampedBandpass(
            lowHz: radio.dsp.bandpassLowHz,
            highHz: radio.dsp.bandpassHighHz,
            sampleRate: radio.sampleRate ?? 12_000
        )
        return Section {
            Toggle("Bandpass", isOn: binding(\.bandpassEnabled))
            if radio.dsp.bandpassEnabled {
                hzSlider("Low", value: bandpassLowBinding, range: 50...min(3_000, nyquist - 100),
                         step: 50, shown: applied.low)
                hzSlider("High", value: bandpassHighBinding, range: 150...nyquist,
                         step: 50, shown: applied.high)
            }
            Toggle("Manual notch", isOn: binding(\.notchEnabled))
            if radio.dsp.notchEnabled {
                hzSlider("Center", value: binding(\.notchHz), range: 100...min(5_000, nyquist), step: 10)
                hzSlider("Width", value: binding(\.notchWidthHz), range: 10...1_000, step: 10)
            }
        } header: {
            Text("This iPhone")
        } footer: {
            Text("Applied to playback only. Recordings are not filtered.")
        }
    }

    private func hzSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                          step: Double, shown: Double? = nil) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: "\(Int((shown ?? value.wrappedValue).rounded())) Hz")
            Slider(value: value, in: range, step: step) {
                Text(title)
            }
        }
    }

    // MARK: Bindings

    private func binding<Value>(_ keyPath: WritableKeyPath<DSPSettings, Value>) -> Binding<Value> {
        Binding(
            get: { radio.dsp[keyPath: keyPath] },
            set: { newValue in
                var dsp = radio.dsp
                dsp[keyPath: keyPath] = newValue
                radio.updateDSP(dsp)
            }
        )
    }

    /// Low edge; pushes the high edge up to keep low ≤ high − 100 Hz.
    private var bandpassLowBinding: Binding<Double> {
        Binding(
            get: { radio.dsp.bandpassLowHz },
            set: { newValue in
                var dsp = radio.dsp
                let limit = nyquist
                dsp.bandpassLowHz = min(max(newValue, 50), limit - 100)
                if dsp.bandpassHighHz < dsp.bandpassLowHz + 100 {
                    dsp.bandpassHighHz = min(dsp.bandpassLowHz + 100, limit)
                }
                radio.updateDSP(dsp)
            }
        )
    }

    /// High edge; pushes the low edge down to keep low ≤ high − 100 Hz.
    private var bandpassHighBinding: Binding<Double> {
        Binding(
            get: { radio.dsp.bandpassHighHz },
            set: { newValue in
                var dsp = radio.dsp
                dsp.bandpassHighHz = min(max(newValue, 150), nyquist)
                if dsp.bandpassLowHz > dsp.bandpassHighHz - 100 {
                    dsp.bandpassLowHz = max(dsp.bandpassHighHz - 100, 50)
                }
                radio.updateDSP(dsp)
            }
        )
    }

    private var thresholdBinding: Binding<Double> {
        Binding(
            get: { Double(radio.dsp.noiseBlankerThreshold) },
            set: { newValue in
                var dsp = radio.dsp
                dsp.noiseBlankerThreshold = Int(newValue.rounded())
                radio.updateDSP(dsp)
            }
        )
    }
}
