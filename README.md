# KiwiSDR Remote for iOS

A native SwiftUI client for remote KiwiSDR receivers: tune, listen, and record
on iPhone, with dedicated layouts for iPhone Duo.

This is the iOS companion to the desktop
[KiwiSDR Remote Client](https://github.com/jeffreycentex/kiwisdr-remote-client).
It keeps the receiver, Quick Tune, and recording features. It leaves out the
desktop-only features: virtual audio cables, rigctld, the HTTP API, headless
mode, and the FLDigi/FLAMP decoders.

**Status:** implemented (Phases 1–5). The iOS app, Live Activity widget
extension, `KiwiKit` protocol package, and `KiwiRemoteCore` library are built
and working, including the iPhone Duo split layout and waterfall display. See
[KiwiRemote/README.md](KiwiRemote/README.md) for setup instructions,
[KiwiKit/README.md](KiwiKit/README.md) for the protocol library, and
[docs/PLAN.md](docs/PLAN.md) for architecture notes.

## Features

| Feature | Status |
|---|---|
| Connect to a Kiwi (host, port, password, TLS) | Implemented. Passwords stored in the Keychain |
| Public receiver finder (`rx.linkfanel.net`), map/list, favorites | Implemented |
| USB, LSB, AM, AMN, AMW, FMN | Implemented (passband/bandwidth UI not yet added) |
| Kiwi noise blanker, Auto Notch, Noise Reduction | Implemented (server-side) |
| Audio Bandpass and Manual Notch | Implemented (`AVAudioUnitEQ`) |
| Quick Tune: 15 buttons, 10-character labels, editor | Implemented. Imports and exports desktop `quicktune.txt` |
| WAV and M4A recording | Implemented (`AVAudioFile`), visible in the Files app |
| Background audio, Lock Screen / Now Playing, Live Activity | Implemented |
| Session-limit handling and countdown | Implemented |
| Audio output | iPhone speaker, wired headset, Bluetooth |
| iPhone Duo inner screen and half-folded split layout | Implemented (iOS 27.1 SDK `ArrangementView`) |
| Waterfall display (Duo inner display) | Implemented (`WaterfallSession` + `WaterfallCard`) |
| Virtual cable, rigctld, HTTP API, headless | Not planned (desktop-only) |
| FLDigi / FLAMP decoding | Not planned (desktop-only) |

## Repository layout

```
kiwisdr-remote-ios/
├── KiwiKit/            Swift package: clean-room Kiwi SND & W/F protocol, codecs, kiwikit-probe CLI
├── KiwiRemoteCore/     Swift package: settings, Quick Tune, DSP, S-meter, receiver list, geo, waterfall
├── KiwiRemote/         SwiftUI iOS app target
├── KiwiRemoteWidgets/  Live Activity widget extension
├── Shared/             ActivityAttributes shared between the app and widget extension
├── project.yml         XcodeGen specification (generates KiwiRemote.xcodeproj)
└── docs/               Plan, protocol spec, captures, app API docs, and icon source
```

## Quick start

```sh
brew install xcodegen
xcodegen generate
open KiwiRemote.xcodeproj
```

Select your Apple Developer team for both the `KiwiRemote` and
`KiwiRemoteWidgets` targets in **Signing & Capabilities**, then build and run.
See [KiwiRemote/README.md](KiwiRemote/README.md) for simulator and device
notes.

To run the package unit tests:

```sh
swift test --package-path KiwiKit
swift test --package-path KiwiRemoteCore
```

## Requirements

- Xcode 27.1 or later (iOS 27.1 SDK, iPhone Duo simulator)
- iOS 27.1 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) to generate `KiwiRemote.xcodeproj`

## License

[MIT](LICENSE). `KiwiKit` is a clean-room Swift implementation written from
`docs/protocol/KIWI_PROTOCOL.md` and the public IMA-ADPCM specification.

## Privacy

See [PRIVACY.md](PRIVACY.md).
