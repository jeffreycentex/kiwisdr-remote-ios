# KiwiSDR Remote for iOS

A native SwiftUI client for remote KiwiSDR receivers: tune, listen, and record
on iPhone, with dedicated layouts for iPhone Duo.

This is the iOS companion to the desktop
[KiwiSDR Remote Client](https://github.com/jeffreycentex/kiwisdr-remote-client).
It keeps the receiver, Quick Tune, and recording features. It leaves out the
desktop-only features: virtual audio cables, rigctld, the HTTP API, headless
mode, and the FLDigi/FLAMP decoders.

**Status:** planning. No code yet. See [docs/PLAN.md](docs/PLAN.md) for the
scope, architecture, and phases, and
[docs/mockups/duo-layouts.html](docs/mockups/duo-layouts.html) for wireframes.

## Scope

| Feature | iOS |
|---|---|
| Connect to a Kiwi (host, port, password, TLS) | Yes. Passwords in the Keychain |
| USB, LSB, AM, AMN, AMW, FMN, bandwidth | Yes |
| Kiwi noise blanker, Auto Notch, Noise Reduction | Yes (server-side) |
| Audio Bandpass and Manual Notch | Yes (`AVAudioUnitEQ`) |
| Quick Tune: 15 buttons, 10-character labels | Yes. Imports and exports desktop `quicktune.txt` |
| WAV and M4A recording | Yes (`AVAudioFile`), visible in the Files app |
| Session-limit handling | Yes |
| Audio output | iPhone speaker, wired headset, Bluetooth |
| iPhone Duo inner screen and half-folded mode | Yes (iOS 27.1 SDK) |
| Virtual cable, rigctld, HTTP API, headless | No |
| FLDigi / FLAMP decoding | No |

## Planned layout

```
kiwisdr-remote-ios/
├── KiwiKit/            Swift package: Kiwi WebSocket protocol, SND/ADPCM, RSSI
├── KiwiRemote/         SwiftUI app target (Xcode project)
├── KiwiRemoteTests/
└── docs/
    ├── PLAN.md
    └── mockups/duo-layouts.html
```

## Requirements

- Xcode 27.1 or later (iOS 27.1 SDK, iPhone Duo simulator)
- iOS 27.1 or later

## License

To be decided. The desktop client is GPL-3.0-or-later. If KiwiKit ports code
from `kiwiclient`, check that project's license first.
