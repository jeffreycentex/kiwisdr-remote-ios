# iOS version plan

Drafted 2026-11-26 from the desktop client at
`jeffreycentex/kiwisdr-remote-client` (main branch).

## Goal

A native SwiftUI client that tunes a KiwiSDR, plays its audio, and records it.
On iPhone Duo, the inner screen gets its own layouts instead of a stretched
phone layout.

## What carries over from the desktop app

| Desktop | iOS |
|---|---|
| Connection, password, TLS verification | Same. Passwords in the Keychain |
| USB, LSB, AM, AMN, AMW, FMN, bandwidth | Same |
| Kiwi-side DSP (noise blanker, Auto Notch, Noise Reduction) | Same. These are server commands |
| Audio Bandpass, Manual Notch (SciPy) | `AVAudioUnitEQ` bandpass and parametric notch |
| Quick Tune presets (15 buttons, 10-character labels) | In-app editor. Import/export the same `name, kHz` file format. Optional iCloud key-value sync |
| WAV and M4A recording (PyAV for M4A) | `AVAudioFile` with PCM or AAC settings. No extra dependency |
| Session limits (45 min without a password, periodic reset) | Same handling, with a countdown in the UI |
| Keyboard shortcuts | Same Command shortcuts with a hardware keyboard |

## Dropped

- Virtual audio cables and PortAudio device selection. Output is the iPhone
  speaker, a wired headset, or Bluetooth, chosen with `AVRoutePickerView`.
- Hamlib rigctld (127.0.0.1:4532).
- HTTP/JSON API (127.0.0.1:7373), `ctl`, headless mode.
- FLDigi modem engine and FLAMP reception (digitalmodes branch).

The app is receive-only and never needs the microphone. Not requesting mic
access keeps Bluetooth in A2DP (high quality) instead of the headset profile.

## Architecture

### KiwiKit (Swift package)

- Kiwi WebSocket protocol on `URLSessionWebSocketTask`.
- SND frame parser, IMA-ADPCM decoder, RSSI/S-meter values.
- Login, keepalive, reconnect, and session-limit tracking.
- Runs in a Swift 6 `actor`. Publishes state with `@Observable` models.
- Ports the protocol parts of `kiwiclient` and the desktop `radio.py`.
  This is the main source of risk, so it is built and tested first against a
  public Kiwi.

### Audio

- `AVAudioEngine`: source node → resample → EQ (bandpass, notch) → mixer → output.
- A tap on the mixer feeds the recorder.
- `AVAudioSession` category `.playback`, Bluetooth A2DP allowed.

### Background and system integration

- `audio` background mode so playback continues when locked.
- Now Playing / Lock Screen: frequency, mode, Kiwi name.
- Live Activity: frequency, S-meter, recording time.

### Storage

- Recordings in the app's Documents folder, exposed in the Files app
  (`UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`), with a share sheet.
  Same file naming as the desktop app.
- Presets and settings in app storage. Kiwi passwords in the Keychain.

### Targets

- Build with the iOS 27.1 SDK. Minimum iOS 27.1, so the iPhone Duo APIs need
  no `#available` checks.

## iPhone Duo

iOS 27.1 SDK APIs used:

- `ArrangementView` with `.arrangementViewStyle(.split)`: primary and secondary
  views side by side on the inner screen.
- `.onHingeChange { old, new in ... }`: `hinge.status` is `.closed`,
  `.partiallyOpen` or `.fullyOpen`; `hinge.angle.degrees` updates continuously.
- `GeometryProxy.reservedRegions(kind:)`: `.division` is the fold crease,
  `.occlusion` covers the Dynamic Island, cameras and window controls.
- `toolbarVerticalBehavior(_:)` and `@Environment(\.toolbarVerticalEdge)`:
  vertical system bars on the outer screen and in inner-screen landscape.
- `toolbarVerticalCompressionBehavior(.prefersTabBar)` if the vertical bar
  runs out of room.

### Layouts

1. **Outer screen (closed):** single column with tabs: Listen, Record, DSP,
   Settings. Vertical bars stay `.automatic`; tuning controls go on the edge
   opposite `toolbarVerticalEdge`.
2. **Inner screen, flat:** `ArrangementView(.split)`.
   - Primary: large frequency readout, S-meter, mode, bandwidth, tuning wheel.
   - Secondary: all 15 Quick Tune buttons, recording, DSP toggles, audio route
     and volume.
3. **Half-folded (`.partiallyOpen`):** "desk radio." One half shows frequency
   and S-meter; the other has the tuning wheel, Quick Tune grid and record
   button. The split comes from the `.division` rect so nothing tappable sits
   on the crease.

### Tuning interaction (all layouts)

- Drag across individual digits, or turn the wheel, with haptics per step.
- Tap the frequency to type a value.
- Quick Tune buttons change frequency only, as on the desktop.

## Phases

1. **KiwiKit and audio:** connect, play and tune on speaker and Bluetooth.
2. **Compact UI:** Listen, Quick Tune, DSP; Keychain; session limits.
3. **Recording:** WAV/M4A, Files app, background audio, Now Playing, Live Activity.
4. **iPhone Duo:** split and half-folded layouts, vertical toolbars,
   Duo simulator testing.
5. **Optional:** waterfall strip on the inner screen from the Kiwi waterfall stream.

## Open questions

- License for this repo.
- Whether to port `kiwiclient` code or reimplement the protocol from its behavior.
- App Store or personal/TestFlight distribution.

## References

- iOS 27.1 iPhone Duo API summary: https://dev.classmethod.jp/en/articles/ios27-1-iphone-duo-new-apis/
- Apple tech talk, "Strike a pose with adaptive layouts on iPhone Duo": https://developer.apple.com/videos/play/tech-talks/111463/
