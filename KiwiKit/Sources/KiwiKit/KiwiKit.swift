/// KiwiKit is the networking and audio-decoding layer of the KiwiSDR Remote
/// iOS app.
///
/// It contains:
/// - `IMAADPCMDecoder`: a decoder for the IMA ADPCM audio the receiver can send.
/// - `PCM`: helpers for raw signed 16-bit PCM payloads and sample conversion.
///
/// - `Protocol/`: pure wire-format code: `KiwiCommand` (client commands),
///   `KiwiServerMessage` (MSG parsing), `SNDFrame` (audio frames),
///   `KiwiFrame` (tag dispatch), `KiwiMode` / `Passband`, `KiwiEncoding`,
///   `WaterfallFrame` / `WaterfallMath` / `WaterfallCommand` (W/F stream).
/// - `Session/`: `KiwiSession` (connection actor), `WaterfallSession`
///   (waterfall actor), `KiwiTransport` and
///   `URLSessionKiwiTransport`, `KiwiServer`, `KiwiEvent`,
///   `SessionLimitPolicy`.
public enum KiwiKit {
    /// The KiwiKit package version.
    public static let version = "0.1.0"
}
