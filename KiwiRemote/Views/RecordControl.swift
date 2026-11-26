import KiwiRemoteCore
import SwiftUI

/// Record / Stop with the elapsed time, and the format menu.
struct RecordControl: View {
    @Environment(RadioController.self) private var radio

    var body: some View {
        HStack(spacing: 12) {
            Button {
                radio.toggleRecording()
            } label: {
                Label(radio.isRecording ? "Stop" : "Record",
                      systemImage: radio.isRecording ? "stop.circle.fill" : "record.circle")
            }
            .buttonStyle(.borderedProminent)
            .tint(radio.isRecording ? Color.red : Color.accentColor)
            .disabled(!radio.isRecording && !radio.canRecord)

            if radio.isRecording {
                // recordedSeconds isn't observed; refresh twice a second.
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    Text(Self.elapsed(radio.recordedSeconds))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.red)
                }
                .accessibilityLabel("Recording time")
            }

            Spacer(minLength: 8)

            Menu {
                Picker("Recording format", selection: formatBinding) {
                    ForEach(RecordingFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }
            } label: {
                Label(radio.recordingFormat.fileExtension.uppercased(), systemImage: "waveform")
                    .font(.caption)
            }
            .disabled(radio.isRecording)
            .accessibilityLabel("Recording format, \(radio.recordingFormat.label)")
        }
    }

    private var formatBinding: Binding<RecordingFormat> {
        Binding(
            get: { radio.recordingFormat },
            set: { radio.recordingFormat = $0 }
        )
    }

    /// Elapsed "M:SS" / "H:MM:SS", rounded down (Countdown.text rounds up).
    static func elapsed(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
