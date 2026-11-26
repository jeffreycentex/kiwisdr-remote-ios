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

## Known limitations

- No Now Playing / Lock Screen info, Live Activity or recording yet (Phase 3).
- No iPhone Duo layouts yet (Phase 4).
- No Quick Tune editing or import/export, no DSP controls (noise blanker,
  noise reduction, notch, bandpass), no bandwidth control and no session-limit
  countdown yet (Phase 2).
- Builds signed with a free Apple ID (personal team) expire after 7 days;
  re-run from Xcode to reinstall.
- App Transport Security is off (`NSAllowsArbitraryLoads`) because most
  public Kiwis are plain `ws://`. `NSAllowsLocalNetworking` is deliberately
  not set: when it is present, iOS ignores `NSAllowsArbitraryLoads`.
