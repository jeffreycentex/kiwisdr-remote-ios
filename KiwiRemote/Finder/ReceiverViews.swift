import KiwiRemoteCore
import SwiftUI

/// Text helpers for receiver rows and details (nonisolated).
enum ReceiverFormat {
    /// "3.2 km · 2.0 mi", "86 km · 53 mi".
    static func distance(_ km: Double) -> String {
        let miles = km / 1.609344
        return "\(number(km)) km · \(number(miles)) mi"
    }

    private static func number(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f", value) : String(format: "%.0f", value)
    }

    /// "2/8 users", "Full 8/8 · may roll over".
    static func users(_ receiver: PublicReceiver) -> String {
        guard receiver.usersMax > 0 else { return "\(receiver.users) users" }
        if receiver.isFull {
            return "Full \(receiver.users)/\(receiver.usersMax) · may roll over"
        }
        return "\(receiver.users)/\(receiver.usersMax) users"
    }

    /// "SNR 31 dB" or "SNR 31/19 dB" (all bands / HF); nil if unknown.
    static func snr(_ receiver: PublicReceiver) -> String? {
        guard let snr = receiver.snr else { return nil }
        if let hf = receiver.snrHF {
            return "SNR \(snr)/\(hf) dB"
        }
        return "SNR \(snr) dB"
    }

    /// "0–30 MHz", with the transverter offset applied.
    static func bands(_ receiver: PublicReceiver) -> String {
        FrequencyText.range(receiver.frequencyRange)
    }
}

/// One line-oriented list row.
struct ReceiverRow: View {
    let ranked: RankedReceiver
    let isFavorite: Bool

    var body: some View {
        let receiver = ranked.receiver
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(receiver.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                if isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .accessibilityLabel("Favorite")
                }
                Spacer(minLength: 4)
                if let km = ranked.distanceKm {
                    Text(ReceiverFormat.distance(km))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if !receiver.locationText.isEmpty {
                Text(receiver.locationText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                Text(ReceiverFormat.users(receiver))
                    .foregroundStyle(receiver.isFull ? Color.orange : Color.secondary)
                if let snr = ReceiverFormat.snr(receiver) {
                    Text(snr)
                        .foregroundStyle(.secondary)
                }
                if receiver.frequencyOffsetKHz != 0 {
                    Text("Transverter")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption.monospacedDigit())
            if !receiver.antenna.isEmpty {
                Text(receiver.antenna)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Details for one receiver, with Connect and Favorite.
struct ReceiverDetailView: View {
    let ranked: RankedReceiver
    /// Called after Connect starts, so the Finder can close.
    let onConnect: () -> Void

    @Environment(RadioController.self) private var radio
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsSwitch = false

    var body: some View {
        let receiver = ranked.receiver
        let isFavorite = radio.isFavorite(id: receiver.id)

        NavigationStack {
            Form {
                Section {
                    Text(receiver.name)
                        .font(.headline)
                    if !receiver.locationText.isEmpty {
                        LabeledContent("Location", value: receiver.locationText)
                    }
                    if let km = ranked.distanceKm {
                        LabeledContent("Distance", value: ReceiverFormat.distance(km))
                    }
                    if let grid = receiver.grid {
                        LabeledContent("Grid", value: grid)
                    }
                }

                Section {
                    LabeledContent("Users", value: ReceiverFormat.users(receiver))
                    if let snr = ReceiverFormat.snr(receiver) {
                        LabeledContent("SNR", value: String(snr.dropFirst(4)))
                    }
                    LabeledContent("Range", value: ReceiverFormat.bands(receiver))
                    if receiver.frequencyOffsetKHz != 0 {
                        LabeledContent("Transverter offset", value: "\(FrequencyText.shortKHz(receiver.frequencyOffsetKHz)) kHz")
                    }
                    if !receiver.covers(frequencyKHz: radio.frequencyKHz) {
                        Label("Doesn't cover \(FrequencyText.shortKHz(radio.frequencyKHz)) kHz", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                } footer: {
                    if receiver.isFull {
                        Text("All channels were busy when the list was made. Many Kiwis pass new listeners on to another receiver (busy rollover), so connecting may still work.")
                    }
                }

                Section {
                    if !receiver.antenna.isEmpty {
                        LabeledContent("Antenna") {
                            Text(receiver.antenna)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    LabeledContent("Address", value: receiver.addressText)
                    if !receiver.softwareVersion.isEmpty {
                        LabeledContent("Software", value: receiver.softwareVersion)
                    }
                    if !receiver.updated.isEmpty {
                        LabeledContent("Listed", value: receiver.updated)
                    }
                }

                Section {
                    Button {
                        if radio.isRecording {
                            confirmsSwitch = true
                        } else {
                            Task { await radio.connect(to: receiver) }
                            onConnect() // closes the Finder (and this sheet with it)
                        }
                    } label: {
                        Label("Connect", systemImage: "play.fill")
                    }
                    .disabled(radio.isBusy)
                    Button {
                        radio.toggleFavorite(receiver)
                    } label: {
                        if isFavorite {
                            Label("Remove from favorites", systemImage: "star.slash")
                        } else {
                            Label("Add to favorites", systemImage: "star")
                        }
                    }
                }
            }
            .navigationTitle("Receiver")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Stop recording and switch?", isPresented: $confirmsSwitch) {
                Button("Switch") {
                    Task { await radio.connect(to: receiver) }
                    onConnect()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your current recording will be saved before connecting to \(receiver.name).")
            }
        }
    }
}
