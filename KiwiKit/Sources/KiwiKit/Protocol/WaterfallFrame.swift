import Foundation

/// Why a message could not be parsed as a `W/F` frame.
public enum WaterfallFrameError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The message does not start with `W/F`.
    case notWaterfall
    /// Starts with `W/F` but is shorter than the 16-byte header.
    case tooShort(length: Int)

    public var description: String {
        switch self {
        case .notWaterfall:
            return "Not a W/F frame"
        case .tooShort(let length):
            return "W/F frame too short (\(length) bytes)"
        }
    }
}

/// One waterfall line (spec §14.4, as verified in §14.8).
///
/// Layout: `W/F`, one skipped byte, then three unsigned 32-bit
/// little-endian words: x_bin (the frame's start in full_span / 2^24 units),
/// a word whose low 16 bits are the zoom and whose bit 16 means "payload is
/// compressed", and the sequence number. The payload follows at byte 16:
/// one byte per bin, or IMA ADPCM when the compressed bit is set.
public struct WaterfallFrame: Sendable, Equatable {

    /// `W/F` in ASCII.
    public static let tag: [UInt8] = [0x57, 0x2F, 0x46]
    /// Tag, skip byte, x_bin, zoom/flags word, sequence.
    public static let headerLength = 16
    /// Bit 16 of the word at offset 8: the payload is IMA ADPCM.
    public static let compressedFlag: UInt32 = 0x0001_0000

    /// Sequence number.
    public let sequence: UInt32
    /// The zoom the frame was made at (low 16 bits of the word at offset 8).
    public let zoom: Int
    /// The payload was IMA ADPCM (bit 16 of the word at offset 8).
    public let isCompressed: Bool
    /// The raw x_bin: the frame's start in full_span / 2^24 units.
    public let startCounter: UInt32
    /// One value (0...255) per bin, in increasing frequency. Usually 1024,
    /// but taken from the message, never assumed.
    public let values: [UInt8]

    public init(sequence: UInt32, zoom: Int, isCompressed: Bool, startCounter: UInt32, values: [UInt8]) {
        self.sequence = sequence
        self.zoom = zoom
        self.isCompressed = isCompressed
        self.startCounter = startCounter
        self.values = values
    }

    /// Parses a whole WebSocket message. Throws `WaterfallFrameError`.
    public init(parsing data: Data) throws {
        try self.init(bytes: [UInt8](data))
    }

    /// Parses a whole WebSocket message. Throws `WaterfallFrameError`.
    ///
    /// The payload is decoded by the frame's own compressed bit, never by
    /// what the client last asked for: the server does not compress zoom 0
    /// even after `SET wf_comp=1` (spec §14.8).
    public init(bytes: [UInt8]) throws {
        guard bytes.count >= 3,
              bytes[0] == Self.tag[0], bytes[1] == Self.tag[1], bytes[2] == Self.tag[2] else {
            throw WaterfallFrameError.notWaterfall
        }
        guard bytes.count >= Self.headerLength else {
            throw WaterfallFrameError.tooShort(length: bytes.count)
        }
        // Byte 3 is skipped unread (a space on real servers).
        let startCounter = Self.uint32LE(bytes, at: 4)
        let word = Self.uint32LE(bytes, at: 8)
        let sequence = Self.uint32LE(bytes, at: 12)
        let compressed = word & Self.compressedFlag != 0
        let payload = bytes[Self.headerLength...]
        self.init(
            sequence: sequence,
            zoom: Int(word & 0xFFFF),
            isCompressed: compressed,
            startCounter: startCounter,
            values: compressed ? WaterfallMath.decodeCompressed(payload) : Array(payload)
        )
    }

    /// Start frequency (left edge of bin 0) in kHz, baseband, for a given
    /// full span (kHz): x_bin × full_span ÷ 2^24.
    public func startKHz(fullSpanKHz: Double) -> Double {
        WaterfallMath.startKHz(counter: startCounter, fullSpanKHz: fullSpanKHz)
    }

    /// Span of this frame in kHz: full span ÷ 2^zoom.
    public func spanKHz(fullSpanKHz: Double) -> Double {
        WaterfallMath.spanKHz(zoom: zoom, fullSpanKHz: fullSpanKHz)
    }

    /// Width of one bin in kHz (span ÷ number of bins); 0 for an empty frame.
    public func binWidthKHz(fullSpanKHz: Double) -> Double {
        values.isEmpty ? 0 : spanKHz(fullSpanKHz: fullSpanKHz) / Double(values.count)
    }

    /// Centre frequency of bin `index` in kHz, baseband.
    public func frequencyKHz(ofBin index: Int, fullSpanKHz: Double) -> Double {
        let width = binWidthKHz(fullSpanKHz: fullSpanKHz)
        return startKHz(fullSpanKHz: fullSpanKHz) + (Double(index) + 0.5) * width
    }

    private static func uint32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }
}

/// Pure waterfall maths (spec §14.3–§14.5, §14.8).
public enum WaterfallMath {

    /// 2^24: the `start=` counter and x_bin unit is full_span ÷ 2^24.
    public static let counterUnits: Double = 16_777_216
    /// Values at the start of each decoded compressed frame that are
    /// decoder settling, not bins (spec §14.8: at the start, not the end).
    public static let compressedPaddingValues = 10
    /// Highest zoom the protocol defines.
    public static let protocolMaxZoom = 14
    /// Full span until `MSG bandwidth` arrives, kHz.
    public static let defaultFullSpanKHz: Double = 30_000

    /// Span at `zoom`, kHz: full span ÷ 2^zoom (negative zoom counts as 0).
    public static func spanKHz(zoom: Int, fullSpanKHz: Double) -> Double {
        fullSpanKHz / Double(sign: .plus, exponent: max(zoom, 0), significand: 1)
    }

    /// Converts a `start=` counter or x_bin to kHz: counter × full_span ÷ 2^24.
    public static func startKHz(counter: UInt32, fullSpanKHz: Double) -> Double {
        Double(counter) * fullSpanKHz / counterUnits
    }

    /// The `start=` counter for a view centred on `centerKHz` (baseband)
    /// at `zoom` (spec §14.3): round(start ÷ full_span × 2^24) with
    /// start = centre − span/2. The start is clamped so the whole span stays
    /// inside 0…full_span (the low edge gives 0, as the server does).
    ///
    /// Example: zoom 10, centre 10 000, span 30 000 → 5 584 213.
    public static func startCounter(centerKHz: Double, zoom: Int, fullSpanKHz: Double) -> UInt32 {
        guard fullSpanKHz.isFinite, fullSpanKHz > 0 else { return 0 }
        let start = clampedStartKHz(centerKHz: centerKHz, zoom: zoom, fullSpanKHz: fullSpanKHz)
        // Rounded down, as the server does (§14.8: cf=7100 at zoom 5 is
        // 3 708 463.79 and the server echoes start=3708463).
        let counter = (start / fullSpanKHz * counterUnits).rounded(.down)
        guard counter.isFinite, counter > 0 else { return 0 }
        return UInt32(min(counter, Double(UInt32.max)))
    }

    /// The centre actually requested after clamping the span into
    /// 0…full_span, kHz.
    public static func clampedCenterKHz(centerKHz: Double, zoom: Int, fullSpanKHz: Double) -> Double {
        guard fullSpanKHz.isFinite, fullSpanKHz > 0 else { return 0 }
        let span = spanKHz(zoom: zoom, fullSpanKHz: fullSpanKHz)
        return clampedStartKHz(centerKHz: centerKHz, zoom: zoom, fullSpanKHz: fullSpanKHz) + span / 2
    }

    private static func clampedStartKHz(centerKHz: Double, zoom: Int, fullSpanKHz: Double) -> Double {
        let span = spanKHz(zoom: zoom, fullSpanKHz: fullSpanKHz)
        let center = centerKHz.isFinite ? centerKHz : fullSpanKHz / 2
        let highest = max(0, fullSpanKHz - span)
        return min(max(center - span / 2, 0), highest)
    }

    /// dBm of one bin: value − 255 + wf_cal (spec §14.8). `maxdb`/`mindb`
    /// do not change the payload; they are for the colour range only.
    public static func dBm(value: UInt8, calibrationDB: Int) -> Double {
        Double(Int(value) - 255 + calibrationDB)
    }

    /// Decodes a compressed W/F payload (spec §14.4, §14.8): IMA ADPCM with
    /// a fresh decoder (predictor 0, index 0) per frame, low nibble first,
    /// two values per byte; the first 10 values are dropped and the rest
    /// clamped to 0...255. 517 bytes → 1034 values → 1024 bins.
    public static func decodeCompressed(_ payload: some Collection<UInt8>) -> [UInt8] {
        var decoder = IMAADPCMDecoder(predictor: 0, stepIndex: 0, nibbleOrder: .lowFirst)
        let samples = decoder.decode(payload)
        guard samples.count > compressedPaddingValues else { return [] }
        return samples.dropFirst(compressedPaddingValues).map { UInt8(clamping: $0) }
    }
}

/// Client commands on the W/F socket (spec §14.3). Never send SND-only
/// commands (`mod`, `AR OK`, squelch, AGC, ...) on W/F.
public enum WaterfallCommand {

    /// `SET maxdb=-10 mindb=-110` (display only; spec §14.8).
    public static let displayRange = "SET maxdb=-10 mindb=-110"
    /// `SET interp=13`: drop sampling + CIC compensation (the Kiwi UI default).
    public static let interpolation = "SET interp=13"
    /// `SET keepalive`.
    public static let keepalive = KiwiCommand.keepalive

    /// True when the server takes the `cf=` form: version_maj +
    /// version_min/1000 ≥ 1.329. False when either is unknown.
    public static func supportsCenterForm(versionMajor: Int?, versionMinor: Int?) -> Bool {
        guard let versionMajor, let versionMinor else { return false }
        // Integer form of maj + min/1000 >= 1.329 (no rounding at 1.329,
        // no overflow for absurd values).
        if versionMajor > 1 { return true }
        if versionMajor < 1 { return false }
        return versionMinor >= 329
    }

    /// The zoom/centre command: `SET zoom=<z> cf=<kHz %.6f>` for new
    /// servers, `SET zoom=<z> start=<counter %.6f>` otherwise. The centre is
    /// clamped so the span stays inside 0…full_span; zoom is clamped to
    /// 0...14.
    public static func view(
        zoom: Int,
        centerKHz: Double,
        fullSpanKHz: Double,
        centerForm: Bool
    ) -> String {
        let z = min(max(zoom, 0), WaterfallMath.protocolMaxZoom)
        if centerForm {
            let center = WaterfallMath.clampedCenterKHz(centerKHz: centerKHz, zoom: z, fullSpanKHz: fullSpanKHz)
            return "SET zoom=\(z) cf=\(sixDecimals(center))"
        }
        let counter = WaterfallMath.startCounter(centerKHz: centerKHz, zoom: z, fullSpanKHz: fullSpanKHz)
        return "SET zoom=\(z) start=\(sixDecimals(Double(counter)))"
    }

    /// `SET wf_speed=<n>`, n clamped to 1...4.
    public static func speed(_ speed: Int) -> String {
        "SET wf_speed=\(min(max(speed, 1), 4))"
    }

    /// `SET wf_comp=<0|1>`.
    public static func compression(_ enabled: Bool) -> String {
        "SET wf_comp=\(enabled ? 1 : 0)"
    }

    /// `%.6f`, always with a `.` decimal separator.
    static func sixDecimals(_ value: Double) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
