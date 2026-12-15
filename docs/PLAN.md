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

Layout uses `ArrangementView` only. Apple's guidance is not to drive layout
from hinge updates, so the app does not use `onHingeChange`; the split
arrangement adapts to portrait, landscape and half-folded postures itself.

iOS 27.1 SDK APIs used:

- `ArrangementView { primary } secondary: { secondary }` with
  `.arrangementViewStyle(.split)`: portrait puts the primary on top,
  landscape puts it on the leading side; sizes adapt when half-folded. On a
  closed iPhone Duo in landscape a split shows only the primary view.
- `.splitArrangementLayoutRatio(0.55)` on the primary pane.
- The `ArrangementView` is the `NavigationStack`'s root content, not inside a
  `ScrollView` or other layout container; each pane has its own `ScrollView`.
  No `NavigationSplitView` or `TabView` inside it.
- Vertical toolbars: `toolbarVerticalBehavior` stays at its default
  (automatic).

### Layouts (as built in Phase 4)

The Listen screen chooses by size class:

1. **Compact width or height** (every iPhone, and the closed Duo's cover
   screen): the single scrolling column from Phases 1–3.
2. **Regular width and height** (the Duo's inner display, flat or
   half-folded): `ArrangementView(.split)`.
   - Primary ("radio"): receiver name, status, session-limit countdown,
     messages, large frequency readout with step controls, mode, S-meter,
     recording, volume and audio route.
   - Secondary ("controls"): Quick Tune grid (wider buttons), connection
     (address, favorites, passwords, Connect), compact DSP toggles with a
     button for the full DSP sheet.

Not built (from the earlier plan): a tab layout on the cover screen, a tuning
wheel, digit dragging, and hinge-driven "desk radio" layouts.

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
5. **Waterfall:** from the Kiwi waterfall stream; on by default in the split
   layout, optional in the single column.
6. **iPad and Mac:** iPad uses the split layout; Apple silicon Macs run the
   iPad app ("Designed for iPad"). App Store screenshots from
   `TOOLS/screenshots.sh`.

## Decisions (formerly open questions)

- License: MIT (`LICENSE`).
- Protocol: reimplemented clean-room from observed behavior
  (`docs/protocol/KIWI_PROTOCOL.md`), not ported from `kiwiclient`.
- Distribution: App Store, iPhone + iPad, with Mac via "Designed for iPad".

## References

- iOS 27.1 iPhone Duo API summary: https://dev.classmethod.jp/en/articles/ios27-1-iphone-duo-new-apis/
- Apple tech talk, "Strike a pose with adaptive layouts on iPhone Duo": https://developer.apple.com/videos/play/tech-talks/111463/
