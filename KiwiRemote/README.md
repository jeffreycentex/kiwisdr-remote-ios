# KiwiRemote (iOS app target)

SwiftUI app for listening to KiwiSDR receivers. It uses the `KiwiKit`
(protocol, session, decoding) and `KiwiRemoteCore` (settings, Quick Tune,
S-meter, frequency math, playback buffer policy) packages from this repo.

## Setup

1. Install XcodeGen: `brew install xcodegen`
2. From the repo root: `xcodegen generate`. This writes
   `KiwiRemote.xcodeproj` and `KiwiRemote/Info.plist` from `project.yml`.
   The project is generated, so it is not committed; run this again after
   adding or removing files.
3. `open KiwiRemote.xcodeproj`
4. Select the KiwiRemote target, open **Signing & Capabilities**, and choose
   your team. `DEVELOPMENT_TEAM` is left empty in `project.yml` on purpose.
5. Run on a device with iOS 27.1 or later. The simulator works for the UI,
   but test audio and Bluetooth on a real iPhone.
6. The first connection to a Kiwi on your LAN shows the **Local Network**
   permission prompt. Allow it. If you denied it, turn it back on in
   Settings > Privacy & Security > Local Network.

## What Phase 1 covers

- Connect to a Kiwi by address (`host`, `host:port`, `http(s)://…` or
  `ws(s)://…`), with an optional receiver password and time-limit exemption
  password. Both passwords are stored in the Keychain, never in UserDefaults.
- ADPCM compression on/off (applies to the next connection).
- Playback with `AVAudioEngine` at the receiver's actual sample rate, through
  the speaker, a wired headset or Bluetooth (route picker next to the volume
  slider). Audio keeps playing in the background and when the phone is locked.
- Automatic reconnects (from KiwiKit), shown in the status line; fatal errors
  stop audio and show the reason.
- Tuning: tap the frequency to type a value (`7074.5`, `7.074 MHz`, …), or
  step down/up with the −/+ buttons (hold to repeat) and the step menu
  (10 Hz to 10 kHz).
- Modes USB, LSB, AM, AMN, AMW, FMN.
- S-meter with S-units, dBm and an ADC overload (OVL) badge.
- Quick Tune: up to 15 preset buttons (frequency only, as on the desktop).
- Frequency, mode, step, address, compression and volume are saved. Tuning,
  mode and presets work before connecting; the values are sent on connect.

## What Phase 2 adds

- **Find a receiver** (magnifying glass): the public list from
  rx.linkfanel.net, cached for an hour (pull to refresh, at most every
  5 minutes). Sort by distance from your location ("Near me", asks for
  when-in-use location), a place name, a Maidenhead grid (`EL09rq`) or
  `lat, lon`. Filters: free channels only, minimum SNR, covers the current
  frequency. List and Map views. Full receivers stay listed because many
  roll new listeners over to another Kiwi.
- **Favorites**: from a receiver's detail, the Finder, or the star menu next
  to the address field (including "Add current address").
- **Quick Tune editor** (Edit in the Quick Tune header): rename, retune,
  reorder, delete, add (max 15), add the current frequency, reset to
  defaults, import/export the desktop `quicktune.txt`.
- **DSP** (sliders button): Kiwi noise blanker, noise reduction and auto
  notch (applied on connect, live while connected), and local bandpass and
  manual notch (`AVAudioUnitEQ`, playback only).
- **Session limits**: 45 minutes without a password and a reset every
  120 minutes (15 s pause, then reconnect), except for receivers on your
  LAN. A countdown appears under the status line.
- **Transverters**: the tuning range follows the receiver's
  `freq_offset`/`bandwidth` and is shown when it isn't 1–32,000 kHz.

## What Phase 3 adds

- **Recording** (Record button under the S-meter; WAV/M4A menu next to it):
  the Kiwi's audio at its native rate, before the local filters, saved to
  On My iPhone › KiwiSDR › Recordings. Recording continues through automatic
  reconnects and the periodic reset (the file has a gap) and stops on
  Disconnect, the session limit or a fatal error. Browse, play, share and
  delete from the Recordings toolbar button.
- **Lock Screen / Control Center**: frequency, mode and receiver; play
  reconnects, pause disconnects, next/previous step through Quick Tune.
- **Live Activity**: frequency, mode, status, S-meter, recording time and the
  session-limit countdown. Starts when a connection first streams and ends on
  Disconnect, the session limit or a fatal error.
- After `xcodegen generate`, select your team for both the KiwiRemote and
  KiwiRemoteWidgets targets.

## What Phase 4 adds

- **iPhone Duo inner display:** when the window is regular width and regular
  height, the Listen screen becomes an `ArrangementView` split. The radio
  pane has the status, a larger frequency readout, mode, S-meter, recording
  and volume. The controls pane has Quick Tune (wider buttons), the connection
  fields and one-tap DSP toggles ("All settings" opens the DSP sheet). Each
  pane scrolls on its own. The split follows portrait/landscape and the
  half-folded posture by itself; the app doesn't use hinge updates for
  layout.
- **Cover screen and other iPhones:** unchanged single column.

### Testing with the iPhone Duo simulator

1. In Xcode 27.1, open the Device Hub and
   add an iPhone Duo simulator if there isn't one.
2. Run the app on it and use the simulator's posture controls:
   - **Inner display, flat, portrait:** radio pane on top, controls below.
   - **Inner display, flat, landscape:** radio pane leading, controls
     trailing.
   - **Half-folded:** the split resizes around the fold; check that nothing
     tappable sits on the crease and both panes still scroll.
   - **Closed (cover screen):** the single-column layout.
3. Xcode previews: `ListenView` has a "Compact" and a "Regular (Duo inner
   display)" preview.

## Known limitations

- No passband / bandwidth control yet.
- Builds signed with a free Apple ID (personal team) expire after 7 days;
  re-run from Xcode to reinstall.
- App Transport Security is off (`NSAllowsArbitraryLoads`) because most
  public Kiwis are plain `ws://`. `NSAllowsLocalNetworking` is deliberately
  not set: when it is present, iOS ignores `NSAllowsArbitraryLoads`.
