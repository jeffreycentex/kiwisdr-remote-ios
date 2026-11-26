# KiwiKit

Swift package used by the KiwiSDR Remote iOS app. It holds the parts of the
client that do not depend on UI: the Kiwi audio (SND) WebSocket protocol,
session handling with reconnects, audio decoding (IMA ADPCM, 16-bit PCM) and
the client-side session-limit policy.

Platforms: iOS 27.1+, macOS 15+ (macOS so the tests run on a Mac). Swift 6
language mode, Foundation only.

## Build and test

```sh
cd KiwiKit
swift build
swift test
```

Or open `Package.swift` in Xcode.

## API overview

**Session** (`Sources/KiwiKit/Session`)

| Type | Purpose |
|---|---|
| `KiwiServer` | Host, port (8073 / 443 default), TLS, access and exemption passwords, user name. `url(timestamp:)` builds `ws[s]://host:port/<ts>/SND`. `KiwiServer(address:)` parses typed text. |
| `KiwiSession` (actor) | `connect()`, `disconnect()`, `tune(frequencyKHz:mode:passband:)`, `setNoiseBlanker(enabled:gateMicroseconds:threshold:)`, `setNoiseReduction(_:)`, `setAutoNotch(_:)`, `setCompression(_:)`; two streams, `events` and `audio`; `frequencyHz` (requested), `tunedFrequencyHz` (sent after clamping), `remoteAddress`. |
| `KiwiEvent` | Control events on `events` (unbounded, never dropped): `stateChanged`, `serverMessage(key:value:)`, `frequencyClamped`, `error(KiwiError)`. |
| `KiwiAudioBlock` | On `audio` (keeps the newest 256 if the consumer lags): Float samples in -1...1 at the server's actual `sample_rate`, sequence, and the frame's S-meter `rssiDBm` (there is no separate RSSI event; throttle the meter yourself). |
| `KiwiConnectionState` | `idle`, `connecting`, `authenticating`, `streaming`, `reconnecting(attempt:after:)`, `disconnected(reason:)`. |
| `KiwiError` | `badPassword(code:)`, `tooBusy`, `serverDown`, `ipLimit`, `redirected`, `transport`, `connectionRefused(tlsRequested:)`, `tlsFailure`, `protocolViolation`, `timeout`, `invalidParameter`. |
| `KiwiSessionConfiguration` | Compression (default on), password mapping, timeouts and retry delays. |
| `KiwiTransport` | The I/O protocol (`connect`, `send(text:)`, `receive`, `close`, `remoteAddress`). `URLSessionKiwiTransport` is the real one; tests use an in-memory fake. |
| `KiwiClock` | Time source (`now()`, `sleep(for:)`), injectable for tests. |
| `SessionLimitPolicy` | Pure 45-minute limit / 120-minute reset rules (spec §10). It never acts; the app evaluates it and calls `disconnect()` / `connect()`. |
| `KiwiRedirect` | Redirect resolution and security checks (spec §11.4). |

**Protocol** (`Sources/KiwiKit/Protocol`): pure, network-free code.
`KiwiCommand` builds every client command; `KiwiServerMessage` parses
`MSG`; `SNDFrame` parses and decodes `SND`; `KiwiFrame` dispatches on the
tag; `KiwiMode` / `Passband` / `FrequencyLimits` do the tuning math;
`KiwiEncoding` does the §3.2 percent-encoding.

**Codec**: `IMAADPCMDecoder`, `PCM`.

## Usage

```swift
import KiwiKit

let server = KiwiServer(
    host: "kiwi.example.net",
    password: nil,
    exemptionPassword: nil,
    identityName: "my-callsign"
)
let session = KiwiSession(server: server)

// Control events: state, errors, server info. Never dropped.
Task {
    for await event in session.events {
        switch event {
        case .stateChanged(let state):
            status.show(state)
        case .error(let error):
            status.show(error.description)
        case .frequencyClamped(_, let tunedHz):
            display.showTuned(hz: tunedHz)
        case .serverMessage:
            break
        }
    }
}

// Audio and S-meter, about 6 blocks/s (compressed) or 23/s (uncompressed).
Task {
    for await block in session.audio {
        // Resample block.samples from block.sampleRate to the device rate.
        player.enqueue(block.samples, rate: block.sampleRate)
        meter.update(block.rssiDBm) // throttle for display
    }
}

try await session.tune(frequencyKHz: 7074, mode: .usb)
await session.connect()
// Later, while streaming (sent at once):
try await session.tune(frequencyKHz: 14_070.5, mode: .usb,
                       passband: Passband(mode: .usb, bandwidthHz: 2400))
try await session.setNoiseBlanker(enabled: true, gateMicroseconds: 100, threshold: 50)
await session.disconnect()
```

**Lifetime:** call `disconnect()` to stop a session. The background loop
holds the session only during a connection attempt, so a session released
without `disconnect()` stops at the next reconnect boundary, but a live
connection keeps running until it ends.

**Frequency:** before the receiver's limits are known (its `freq_offset` /
`bandwidth` messages, which real servers send after `sample_rate`), any
positive frequency is accepted, including transverter frequencies above
32 MHz. The session re-clamps and re-sends `SET mod` when the limits arrive,
keeps the requested frequency in `frequencyHz`, and reports a real clamp with
`.frequencyClamped`.

Session limits:

```swift
let policy = SessionLimitPolicy()
var limits = SessionLimitState(hasPassword: server.hasPassword)
// On .stateChanged(.streaming), once per session:
//   limits.isLocalReceiver = SessionLimitPolicy.isLocalReceiver(
//       remoteAddress: await session.remoteAddress)
//   limits.markConnected(at: Date())
// Every 0.5 s:
switch policy.action(at: Date(), state: limits) {
case .endSession: await session.disconnect()
case .periodicReset(let pause): /* disconnect, sleep `pause`, connect */ break
case .keepGoing: break
}
```

Decide locality from `session.remoteAddress` (the receiver's IP), never from
the server's `is_local` message: behind a reverse proxy the Kiwi reports
every client as local. `URLSessionKiwiTransport` gets the address by
resolving the host right after the upgrade, because URLSession does not
expose the peer of an open WebSocket.

Notes for the app target:

- **App Transport Security.** `ws://` is plaintext. Choose one:
  - LAN receivers only: `NSAllowsLocalNetworking`.
  - Public `ws://` Kiwis too (most of them): `NSAllowsArbitraryLoads` alone,
    which also covers the LAN. Do **not** add `NSAllowsLocalNetworking`
    next to it: on iOS 10 and later, `NSAllowsArbitraryLoads` is ignored
    (treated as NO) when `NSAllowsLocalNetworking` is present.
  - Or per-domain exceptions under `NSExceptionDomains`.

  Without an exception, connections fail as `KiwiError.tlsFailure`
  ("App Transport Security blocked a plaintext connection"). Connecting to a
  LAN address also needs `NSLocalNetworkUsageDescription` for the Local
  Network permission prompt.
- **TLS is optional on Kiwis.** A refused connection with TLS on is reported
  as `connectionRefused(tlsRequested: true)` (fatal): suggest turning
  https off.

## Clean room

Implemented from docs/protocol/KIWI_PROTOCOL.md (sections 1-12) and the
public IMA ADPCM standard; not derived from kiwiclient source.

## Live check: `kiwikit-probe`

A command-line tool (macOS) that connects to a real receiver with
`KiwiSession`, records audio to a WAV file, and prints the session's events
and a summary (sample rate reported vs measured, sequence gaps, S-meter range,
level). It exits 0 on `PASS`, 3 on `CHECK` (connected but something looks
off), 1 on failure.

    swift run kiwikit-probe 10.0.99.161:8073
    swift run kiwikit-probe 10.0.99.161:8073 --no-compression --out pcm.wav
    swift run kiwikit-probe newbraunfels.proxy.kiwisdr.com:8073 --freq 7074 --mode usb
    swift run kiwikit-probe https://kiwi.x26.de --seconds 5
    KIWI_PASSWORD=secret swift run kiwikit-probe kiwi.example.net:8073

Command-line tools are not subject to App Transport Security, so plain
`ws://` receivers work without an exception (the iOS app still needs one).
