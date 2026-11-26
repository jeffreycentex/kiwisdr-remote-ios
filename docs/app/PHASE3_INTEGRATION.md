# Phase 3 integration guide

How to wire the Phase 3 components into `RadioController` and the Listen
screen. The components are finished and self-contained; nothing in them
depends on `RadioController`. The snippets below use the property names in
`KiwiRemote/RadioController.swift` as of Phase 1, plus the Phase 2 Core
additions (`settings.recordingFormat`, `settings.receiverName`). Where Phase 2
adds names this guide can't know (the session-limit deadline), they are marked
`<Phase 2>`.

## New files

| File | Target | What |
|---|---|---|
| `KiwiRemote/Recording/Recorder.swift` | app | WAV/M4A writer, fed `KiwiAudioBlock`s from any thread |
| `KiwiRemote/Recording/RecordingsView.swift` | app | List, play/pause, share, delete of Documents/Recordings |
| `KiwiRemote/System/NowPlayingController.swift` | app | Lock Screen info + remote commands |
| `KiwiRemote/System/LiveActivityController.swift` | app | Start/update (throttled)/end the Live Activity |
| `Shared/KiwiActivityAttributes.swift` | app + widget | `ActivityAttributes` and `ContentState` |
| `KiwiRemoteWidgets/KiwiRemoteWidgetsBundle.swift` | widget | `@main` bundle |
| `KiwiRemoteWidgets/KiwiLiveActivity.swift` | widget | Lock Screen + Dynamic Island UI |

`project.yml` gains the `KiwiRemoteWidgets` app extension (embedded in the
app), `Shared` in both targets, and the Info.plist keys
`NSSupportsLiveActivities`, `UIFileSharingEnabled`,
`LSSupportsOpeningDocumentsInPlace` and `NSLocationWhenInUseUsageDescription`.
Run `xcodegen generate` again, then pick your team for **both** targets under
Signing & Capabilities (the widget's bundle id is
`org.jeffreyrandow.KiwiRemote.Widgets`).

## 1. Properties in `RadioController`

Add next to `private let audio = AudioOutput()`:

```swift
// MARK: Phase 3

/// nil only if Documents can't be resolved (never in practice).
private let recorder: Recorder? = {
    guard let directory = try? Recorder.recordingsDirectory() else { return nil }
    return Recorder(directory: directory)
}()
private let nowPlaying = NowPlayingController()
private let liveActivity = LiveActivityController()

/// The file being written, or nil.
private(set) var recordingURL: URL?
/// When the current recording started (UI timer and Live Activity).
private(set) var recordingStartedAt: Date?
var isRecording: Bool { recordingURL != nil }
/// Seconds actually written (input frames / rate). Not observed: read it
/// from a `TimelineView` (see section 5).
var recordedSeconds: Double { recorder?.recordedSeconds ?? 0 }
/// Recording can start once the Kiwi's rate is known.
var canRecord: Bool { status == .streaming && sampleRate != nil && recorder != nil }

/// The receiver's display name: the list/favorite name (Phase 2), else the
/// host as typed.
var receiverDisplayName: String {
    if let name = settings.receiverName, !name.isEmpty { return name }
    let address = settings.address.trimmingCharacters(in: .whitespacesAndNewlines)
    return address.isEmpty ? "KiwiSDR" : address
}
```

At the end of `init(store:)`:

```swift
recorder?.onError = { [weak self] message in
    // Called on the recorder's queue.
    Task { @MainActor in
        self?.recordingDidFail(message)
    }
}
nowPlaying.configure(
    onPlay: { [weak self] in
        guard let self, !self.hasSession else { return }
        Task { await self.connect() }
    },
    onPause: { [weak self] in
        guard let self, self.hasSession else { return }
        Task { await self.disconnect() }
    },
    onNext: { [weak self] in self?.selectAdjacentPreset(+1) },
    onPrevious: { [weak self] in self?.selectAdjacentPreset(-1) }
)
```

## 2. Feed the recorder from the audio consumer task

In `startConsumers(for:)`, capture the recorder next to `output` and append
**before** `output.enqueue(block)`. This records the Kiwi's audio at its
native rate (~12 kHz), before the local EQ, as the desktop does:

```swift
let audioStream = session.audio
let output = audio
let recorder = self.recorder          // Recorder is Sendable
audioTask = Task.detached(priority: .userInitiated) { [weak self] in
    var throttle = MeterThrottle(interval: .milliseconds(100))
    var overflowSinceLastPublish = false
    for await block in audioStream {
        if Task.isCancelled { return }
        // Recorder first (non-blocking; a lock read when not recording).
        if let recorder, recorder.isRecording {
            recorder.append(block)
        }
        // Straight to the audio queue; no main-actor hop per block.
        output.enqueue(block)
        // ... unchanged ...
    }
}
```

`append` never blocks (it hops onto the recorder's queue). Don't move it
behind the meter throttle.

## 3. Start / stop recording

```swift
// MARK: - Recording

func toggleRecording() {
    if isRecording { stopRecording() } else { startRecording() }
}

func startRecording() {
    guard !isRecording, let recorder, let rate = sampleRate, status == .streaming else { return }
    let format = settings.recordingFormat
    let now = Date()
    let name = RecordingName.make(
        date: now,
        frequencyKHz: settings.frequencyKHz,
        mode: settings.mode,
        receiverName: receiverDisplayName,
        format: format
    )
    do {
        recordingURL = try recorder.start(format: format, fileName: name, sampleRate: rate)
        recordingStartedAt = now
        lastError = nil
    } catch {
        lastError = "Couldn't start recording: \(error.localizedDescription)"
    }
    refreshSystemUI()
}

/// Finishes the file (synchronous; M4A is only playable after this).
func stopRecording() {
    guard isRecording else { return }
    recorder?.stop()
    recordingURL = nil
    recordingStartedAt = nil
    refreshSystemUI()
}

private func recordingDidFail(_ message: String) {
    // The recorder has already stopped itself and kept the partial file.
    recordingURL = nil
    recordingStartedAt = nil
    lastError = message
    refreshSystemUI()
}
```

`sampleRate` is set by the first throttled meter update, so the Record button
is enabled ~100 ms after streaming starts. If the Kiwi's rate later changes
by more than 1 Hz the recorder keeps writing at the file's rate (no
resampling; noted in `Recorder.write`).

**Stop on disconnect.** In `tearDownSession(sendDisconnect:)`, before
`audio.stop()`:

```swift
stopRecording()
liveActivity.end()
```

`tearDownSession` runs for user disconnects, fatal failures and reconnecting
to another receiver, so this covers all three. Recording deliberately
continues through automatic reconnects (`.reconnecting`): the file just has a
gap, as on the desktop.

## 4. Now Playing and the Live Activity

One helper, called after every change that should be visible outside the app:

```swift
// MARK: - Lock Screen / Live Activity

private func refreshSystemUI() {
    let title = "\(FrequencyMath.display(kHz: settings.frequencyKHz)) kHz \(settings.mode.uiLabel)"
    nowPlaying.update(title: title, subtitle: receiverDisplayName, isPlaying: status == .streaming)
    liveActivity.update(activityState())   // no-op when no activity is running
}

private func activityState() -> KiwiActivityAttributes.ContentState {
    KiwiActivityAttributes.ContentState(
        frequencyText: FrequencyMath.display(kHz: settings.frequencyKHz),
        modeText: settings.mode.uiLabel,
        statusText: statusText,
        sMeterLabel: sMeterLabel,
        sMeterFraction: sMeterDBm.map { SMeter.fraction(dBm: $0) } ?? 0,
        isRecording: isRecording,
        recordingStartedAt: recordingStartedAt,
        sessionEndsAt: nil // <Phase 2>: the session-limit deadline as a Date, if any
    )
}
```

Call sites:

| Where | Call |
|---|---|
| End of `setStatus(_:text:)` | `refreshSystemUI()` (state and status text) |
| `tune(kHz:)` after `saveSettings()`, `setMode(_:)` after `saveSettings()`, and where `pushTuning` corrects `settings.frequencyKHz` | `refreshSystemUI()` |
| Receiver name changes (Phase 2: selecting a list entry/favorite, editing `address`) | `refreshSystemUI()` |
| `startRecording` / `stopRecording` / `recordingDidFail` | already above |
| Session-limit deadline set/cleared/reset `<Phase 2>` | `refreshSystemUI()` |
| End of `apply(_:from:)` (S-meter, ≤ 10/s) | `liveActivity.update(activityState())` only; `LiveActivityController` throttles S-meter-only changes to one per 5 s |

Don't update Now Playing from `apply`: the S-meter isn't shown there and
10 writes/s to `MPNowPlayingInfoCenter` are wasteful.

**Start the Live Activity on the first `.streaming`**, in
`handle(_ state:from:)`:

```swift
case .streaming:
    lastError = nil
    setStatus(.streaming, text: "Connected")   // calls refreshSystemUI()
    if !liveActivity.isActive {
        liveActivity.start(receiverName: receiverDisplayName, state: activityState())
    }
    // ... remoteAddress task unchanged ...
```

`isActive` stays true across `.reconnecting` → `.streaming`, so automatic
reconnects update the existing activity instead of starting a new one.

**End it** on disconnect and failure: `liveActivity.end()` in
`tearDownSession` (section 3) covers `disconnect()`, the fatal
`.disconnected(.failed)` path and a new `connect()`. Also end it in
`disconnect()`'s `.userRequested` path if Phase 2 adds one that doesn't go
through `tearDownSession`.

**Now Playing on disconnect:** keep calling `update(..., isPlaying: false)`
(via `setStatus` → `refreshSystemUI`); do not call `nowPlaying.clear()`. Keeping
the info lets the Lock Screen play button reconnect. `clear()` is only for a
future "forget receiver" action.

### Quick Tune next / previous

```swift
/// `direction` +1 / −1: the next or previous Quick Tune preset, wrapping.
/// If the current frequency isn't a preset, the nearest one above / below.
func selectAdjacentPreset(_ direction: Int) {
    let list = Array(settings.presets.prefix(QuickTuneFile.maxPresets))
    guard !list.isEmpty else { return }
    let current = settings.frequencyKHz
    let target: QuickTunePreset
    if let index = list.firstIndex(where: { abs($0.frequencyKHz - current) < 0.0005 }) {
        target = list[(index + direction + list.count) % list.count]
    } else {
        let sorted = list.sorted { $0.frequencyKHz < $1.frequencyKHz }
        if direction > 0 {
            target = sorted.first { $0.frequencyKHz > current } ?? sorted[0]
        } else {
            target = sorted.last { $0.frequencyKHz < current } ?? sorted[sorted.count - 1]
        }
    }
    selectPreset(target)
}
```

## 5. Listen screen

Record button and elapsed time (e.g. in the radio card under the S-meter, or
in the Phase 2 Record tab):

```swift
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
                // recordedSeconds isn't observed; refresh once a second.
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(Countdown.text(remaining: radio.recordedSeconds))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.red)
                }
                .accessibilityLabel("Recording time")
            }
            Spacer()
            Text(radio.settings.recordingFormat.label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
```

(`Countdown.text(remaining:)` formats any non-negative duration as `M:SS` /
`H:MM:SS`, so it doubles as the elapsed-time formatter; it rounds up, which is
harmless here.)

Recordings entry, in `ListenView`'s `NavigationStack`:

```swift
.toolbar {
    ToolbarItem(placement: .topBarTrailing) {
        NavigationLink {
            RecordingsView(activeRecording: radio.recordingURL)
        } label: {
            Label("Recordings", systemImage: "waveform")
        }
    }
}
```

`ListenView` needs `@Environment(RadioController.self) private var radio` for
this. `RecordingsView` marks the file being written (no play/delete/share for
it) and stops its own playback when it disappears.

Format picker (Phase 2 settings screen), bound to
`settings.recordingFormat`:

```swift
Picker("Recording format", selection: $bindable.recordingFormat) {
    ForEach(RecordingFormat.allCases) { Text($0.label).tag($0) }
}
```

(add a `recordingFormat` get/set pass-through on `RadioController` like
`compression`, calling `saveSettings()`; disable the picker while recording).

## 6. Behaviour notes

- **Formats.** WAV: 16-bit PCM mono at `Int(sampleRate.rounded())` Hz, the
  samples exactly as received. M4A: AAC-LC mono at 12000 Hz, written without
  resampling (a Kiwi's 11999/12001 Hz is within 0.01 % of 12000); other
  input rates (e.g. 20250 Hz) are resampled with `AVAudioConverter` to the
  next standard AAC rate. Encoder quality `.high`, bit rate chosen by the
  encoder.
- **Crash safety.** An M4A is only playable after `stopRecording()`. If the app
  is killed while recording, the M4A is lost; a WAV keeps its audio (its
  header length may be wrong; most players cope).
- **Recordings and the Files app:** On My iPhone › KiwiSDR › Recordings.
  Included in device backups.
- **Playback of recordings** uses the same `.playback` audio session as live
  audio; both can play at once. Disconnecting deactivates the session and may
  pause a recording that is playing.
- **Lock Screen play (reconnect)** from the background works only while
  KiwiSDR is still the system's Now Playing app. If iOS refuses to activate
  the audio session (`AudioOutput.start` throws), `connect()` shows the error
  as usual.
- **Live Activities** must be started while the app is in the foreground
  (first `.streaming` normally is). Users can turn them off in Settings ›
  KiwiSDR; `start` then does nothing. iOS ends an activity after 8 hours (it
  stays on the Lock Screen up to 4 more hours, shown as "Not updating" once
  stale). The widget shows "Not updating" when no update arrived for 2 min
  (e.g. the app was killed).
