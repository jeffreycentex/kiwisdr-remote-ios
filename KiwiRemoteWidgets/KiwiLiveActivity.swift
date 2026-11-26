import ActivityKit
import SwiftUI
import WidgetKit

/// Lock Screen and Dynamic Island presentation of `KiwiActivityAttributes`.
struct KiwiLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: KiwiActivityAttributes.self) { context in
            KiwiLockScreenView(
                receiverName: context.attributes.receiverName,
                state: context.state,
                isStale: context.isStale
            )
            .padding()
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text(state.modeText)
                            .font(.headline)
                    } icon: {
                        Image(systemName: KiwiActivityStyle.antennaSymbol)
                    }
                    .foregroundStyle(.tint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if state.isRecording {
                        RecordingBadge(startedAt: state.recordingStartedAt)
                    } else {
                        Text(state.sMeterLabel)
                            .font(.headline.monospacedDigit())
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(state.frequencyText)
                            .font(.title2.monospacedDigit().weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                        Text("kHz")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        SMeterBar(fraction: state.sMeterFraction)
                        HStack {
                            Text(context.attributes.receiverName)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            StatusOrCountdown(state: state, isStale: context.isStale)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: KiwiActivityStyle.antennaSymbol)
                    .foregroundStyle(.tint)
            } compactTrailing: {
                if state.isRecording {
                    RecordingDot()
                } else {
                    Text(KiwiActivityStyle.shortFrequency(state.frequencyText))
                        .font(.caption.monospacedDigit())
                        .lineLimit(1)
                        .frame(maxWidth: 64)
                }
            } minimal: {
                if state.isRecording {
                    RecordingDot()
                } else {
                    Image(systemName: KiwiActivityStyle.antennaSymbol)
                        .foregroundStyle(.tint)
                }
            }
            .keylineTint(state.isRecording ? Color.red : Color.accentColor)
        }
    }
}

// MARK: - Lock Screen

private struct KiwiLockScreenView: View {
    let receiverName: String
    let state: KiwiActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: KiwiActivityStyle.antennaSymbol)
                    .foregroundStyle(.tint)
                Text(receiverName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 8)
                if state.isRecording {
                    RecordingBadge(startedAt: state.recordingStartedAt)
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(state.frequencyText)
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("kHz")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(state.modeText)
                    .font(.headline)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.2), in: Capsule())
            }

            HStack(spacing: 8) {
                SMeterBar(fraction: state.sMeterFraction)
                Text(state.sMeterLabel)
                    .font(.subheadline.monospacedDigit())
                    .frame(minWidth: 52, alignment: .trailing)
            }

            StatusOrCountdown(state: state, isStale: isStale)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Pieces

/// Status text, plus a reconnect countdown and the session-limit countdown
/// if set.
private struct StatusOrCountdown: View {
    let state: KiwiActivityAttributes.ContentState
    let isStale: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(isStale ? "Not updating" : state.statusText)
                .lineLimit(1)
            if let at = state.reconnectAt, !isStale {
                // "Periodic reset 0:12" / "Reconnecting 0:04", rendered live.
                let now = Date()
                Text(timerInterval: min(now, at)...at, countsDown: true)
                    .monospacedDigit()
                    .frame(maxWidth: 50, alignment: .leading)
            }
            if let end = state.sessionEndsAt, !isStale {
                Text("·")
                Image(systemName: "timer")
                // The range must not be inverted; past deadlines show 0:00.
                let now = Date()
                Text(timerInterval: min(now, end)...end, countsDown: true)
                    .monospacedDigit()
                    .frame(maxWidth: 70, alignment: .leading)
            }
        }
    }
}

/// Red dot plus the elapsed recording time (live, rendered by the system).
private struct RecordingBadge: View {
    let startedAt: Date?

    var body: some View {
        HStack(spacing: 4) {
            RecordingDot()
            if let startedAt {
                // Counts up from the start; the 24 h upper bound only limits
                // the range.
                Text(timerInterval: startedAt...startedAt.addingTimeInterval(24 * 3600), countsDown: false)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.red)
                    .frame(maxWidth: 70, alignment: .trailing)
            } else {
                Text("REC")
                    .font(.caption.bold())
                    .foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recording")
    }
}

private struct RecordingDot: View {
    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 10, height: 10)
            .accessibilityLabel("Recording")
    }
}

private struct SMeterBar: View {
    let fraction: Double

    var body: some View {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                Capsule()
                    .fill(clamped >= KiwiActivityStyle.s9Fraction ? Color.orange : Color.green)
                    .frame(width: geometry.size.width * clamped)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

enum KiwiActivityStyle {
    static let antennaSymbol = "antenna.radiowaves.left.and.right"

    /// Bar position of S9 (−73 dBm) on the −127…−13 dBm scale.
    static let s9Fraction = (127.0 - 73.0) / (127.0 - 13.0)

    /// "10,000.000" → "10000", "7,074.500" → "7074.5" (for the compact
    /// Dynamic Island).
    static func shortFrequency(_ text: String) -> String {
        var result = text.replacingOccurrences(of: ",", with: "")
        if result.contains(".") {
            while result.hasSuffix("0") { result.removeLast() }
            if result.hasSuffix(".") { result.removeLast() }
        }
        return result
    }
}
