# KiwiSDR Remote for iOS

A native SwiftUI client for remote KiwiSDR receivers: tune, listen, record and
watch the waterfall on iPhone, iPhone Duo, iPad, and Apple silicon Macs
("Designed for iPad").

This is the iOS companion to the desktop
[KiwiSDR Remote Client](https://github.com/jeffreycentex/kiwisdr-remote-client).
It keeps the receiver, Quick Tune, and recording features. It leaves out the
desktop-only features: virtual audio cables, rigctld, the HTTP API, headless
mode, and the FLDigi/FLAMP decoders.

**Status:** implemented (Phases 1–5) and preparing for App Store submission.
The iOS app, Live Activity widget extension, `KiwiKit` protocol package, and
`KiwiRemoteCore` library are built and working, including the split layout
(iPhone Duo inner display, iPad, Mac) and the waterfall. See
[KiwiRemote/README.md](KiwiRemote/README.md) for setup instructions,
[KiwiKit/README.md](KiwiKit/README.md) for the protocol library, and
[docs/PLAN.md](docs/PLAN.md) for architecture notes.

## Features

| Feature | Status |
|---|---|
| Connect to a Kiwi (host, port, password, TLS) | Implemented. Passwords stored in the Keychain |
| Public receiver finder (`rx.linkfanel.net`), map/list, favorites | Implemented |
| USB, LSB, AM, AMN, AMW, FMN | Implemented (passband/bandwidth UI not yet added) |
| Waterfall | Implemented. On by default in the split layout, off by default (one tap to show) in the single column. Tap to tune, −/+ zoom, drag to pan, automatic or manual levels, cellular switch |
| Kiwi noise blanker, Auto Notch, Noise Reduction | Implemented (server-side) |
| Audio Bandpass and Manual Notch | Implemented (`AVAudioUnitEQ`) |
| Quick Tune: 15 buttons, 10-character labels, editor | Implemented. Imports and exports desktop `quicktune.txt` |
| WAV and M4A recording | Implemented (`AVAudioFile`), visible in the Files app |
| Background audio, Lock Screen / Now Playing, Live Activity | Implemented |
| Session-limit handling and countdown | Implemented |
| Audio output | Built-in speaker, wired headset, Bluetooth (route picker) |
| Split layout: iPhone Duo inner display (flat and half-folded), iPad, Mac | Implemented (iOS 27.1 SDK `ArrangementView`) |
| Single-column layout: iPhone, iPhone Duo cover screen, narrow iPad windows | Implemented |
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
├── TOOLS/              screenshots.sh: App Store and README screenshots from the simulators
├── project.yml         XcodeGen specification (generates KiwiRemote.xcodeproj)
└── docs/               Plan, protocol spec, captures, app API docs, icon source, screenshots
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

## Screenshots

| iPhone 17 | iPhone Duo, closed | iPhone Duo, open | iPad Pro 13-inch |
|---|---|---|---|
| <img src="docs/screenshots/iphone/1-listen.png" width="180" alt="Listen screen on iPhone 17"> | <img src="docs/screenshots/duo-outer/1-listen.png" width="180" alt="Listen screen on the iPhone Duo cover screen"> | <img src="docs/screenshots/duo-inner/1-listen.png" width="220" alt="Split layout with waterfall on the iPhone Duo inner display"> | <img src="docs/screenshots/ipad/1-listen.png" width="240" alt="Split layout with waterfall on iPad"> |

Each device folder in [docs/screenshots](docs/screenshots) has five
screenshots: `1-listen`, `2-finder` (receiver finder), `3-dsp`,
`4-quicktune` (Quick Tune editor), `5-recordings`.

### App Store screenshot sizes

| App Store Connect slot | Folder | Device | Size (portrait) | Required |
|---|---|---|---|---|
| iPhone with Dynamic Island (medium display) | `iphone` | iPhone 17 | 1206 × 2622 | Yes |
| iPad 13-inch display | `ipad` | iPad Pro 13-inch | 2064 × 2752 | Yes (the app runs on iPad) |
| iPhone Duo, outer display | `duo-outer` | iPhone Duo, closed | 1398 × 2034 | From April 2027 for the iOS 27.1 SDK; adds the iPhone Duo badge now |
| iPhone Duo, inner display | `duo-inner` | iPhone Duo, open | 2007 × 2853, or 2853 × 2007 landscape (current set) | Same as above |

The Mac ("Designed for iPad") has no screenshot slot of its own; the
App Store shows the iPad screenshots. App Store Connect scales the iPhone and
iPad sets down for smaller devices. Screenshots must be PNG or JPEG without
transparency; the script removes the alpha channel.

### Regenerating the screenshots

```sh
TOOLS/screenshots.sh                  # all four devices
TOOLS/screenshots.sh iphone ipad      # some of them
KIWI=host:port TOOLS/screenshots.sh   # another receiver (default 10.0.99.161:8073)
```

The script builds the Debug app, boots each simulator with a clean status bar
(9:41, full battery), launches the app in screenshot mode connected to a live
Kiwi, opens each screen and saves it at the exact App Store size, in the
orientation the device is in (App Store Connect accepts portrait and
landscape). The iPhone
Duo can't be folded from the command line (`simctl` has no posture command),
so the script pauses and asks you to open or close it with the pose buttons
in Xcode's Device Hub. It picks the Duo display that matches each pose, since
a plain capture of a closed Duo shows the (black) inner display. Screenshot mode exists only in Debug
builds; see `KiwiRemote/Screenshots/ScreenshotMode.swift`.

## Requirements

- Xcode 27.1 or later (iOS 27.1 SDK, iPhone Duo simulator)
- iOS / iPadOS 27.1 or later; Apple silicon Mac for "Designed for iPad"
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) to generate `KiwiRemote.xcodeproj`

## License

[MIT](LICENSE). `KiwiKit` is a clean-room Swift implementation written from
`docs/protocol/KIWI_PROTOCOL.md` and the public IMA-ADPCM specification.

## Privacy

See [PRIVACY.md](PRIVACY.md).
