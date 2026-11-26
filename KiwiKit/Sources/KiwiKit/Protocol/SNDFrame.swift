import Foundation

/// The SND flags byte (spec §6.2). Unknown bits are preserved in `rawValue`
/// and ignored.
///
/// Real servers (v1.902) set 0x01 and 0x04 on the first frame of a
/// connection (0x15 compressed, 0x05 uncompressed). Their meaning is
/// unknown; they are kept as raw bits and do not affect decoding.
public struct SNDFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    /// 0x02: the receiver's ADC clipped.
    public static let adcOverflow = SNDFlags(rawValue: 0x02)
    /// 0x08: two-channel (IQ / stereo) payload with a GPS header.
    public static let stereo = SNDFlags(rawValue: 0x08)
    /// 0x10: payload is IMA ADPCM.
    public static let compressed = SNDFlags(rawValue: 0x10)
    /// 0x80: uncompressed samples are little-endian.
    public static let littleEndian = SNDFlags(rawValue: 0x80)
}

/// One audio frame (spec §6.1).
public struct SNDFrame: Sendable, Equatable {

    /// `SND` in ASCII.
    public static let tag: [UInt8] = [0x53, 0x4E, 0x44]
    /// Tag, flags, sequence and S-meter.
    public static let headerLength = 10
    /// Header plus the 10-byte GPS header of a stereo frame.
    public static let stereoHeaderLength = 20

    public let flags: SNDFlags
    /// Sequence number (uint32, little-endian on the wire).
    public let sequence: UInt32
    /// Raw S-meter value (uint16, big-endian on the wire).
    public let rawSMeter: UInt16
    /// Everything after the 10-byte header. For a stereo frame this starts
    /// with the GPS header.
    public let payload: [UInt8]

    public init(flags: SNDFlags, sequence: UInt32, rawSMeter: UInt16, payload: [UInt8]) {
        self.flags = flags
        self.sequence = sequence
        self.rawSMeter = rawSMeter
        self.payload = payload
    }

    /// `0.1 × raw − 127` dBm (computed as `raw / 10 − 127`, which is exact
    /// for the worked examples).
    public static func rssiDBm(raw: UInt16) -> Double {
        Double(raw) / 10.0 - 127.0
    }

    /// The signal strength in dBm.
    public var rssiDBm: Double {
        Self.rssiDBm(raw: rawSMeter)
    }

    public var isStereo: Bool { flags.contains(.stereo) }
    public var isCompressed: Bool { flags.contains(.compressed) }
    public var hasADCOverflow: Bool { flags.contains(.adcOverflow) }

    /// Parses a whole WebSocket message.
    public static func parse(_ bytes: [UInt8]) -> SNDParseResult {
        guard bytes.count >= 3, bytes[0] == tag[0], bytes[1] == tag[1], bytes[2] == tag[2] else {
            return .notSND
        }
        guard bytes.count >= headerLength else {
            return .tooShort(length: bytes.count)
        }
        let flags = SNDFlags(rawValue: bytes[3])
        let sequence = UInt32(bytes[4])
            | UInt32(bytes[5]) << 8
            | UInt32(bytes[6]) << 16
            | UInt32(bytes[7]) << 24
        let rawSMeter = UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        let payload = Array(bytes[headerLength...])
        let frame = SNDFrame(flags: flags, sequence: sequence, rawSMeter: rawSMeter, payload: payload)
        return flags.contains(.stereo) ? .stereo(frame) : .mono(frame)
    }

    /// Parses a whole WebSocket message.
    public static func parse(_ data: Data) -> SNDParseResult {
        parse([UInt8](data))
    }

    /// Decodes a mono frame's payload to signed 16-bit samples, using the
    /// frame's own flags (spec §6.2, §6.3):
    ///
    /// - compressed (0x10): IMA ADPCM, low nibble first, continuing from
    ///   `decoder`'s state. The caller owns the decoder and keeps it for the
    ///   whole connection (§7.3). Every compressed frame must go through
    ///   here, including the first of a connection, even if its audio is then
    ///   discarded, or later frames decode wrongly.
    /// - else: 16-bit PCM, big-endian, or little-endian when 0x80 is set.
    ///   (Spec §12 item 7: the desktop ignores 0x80 outside camp mode; we
    ///   honour it as recommended. Identical whenever the bit is clear.)
    ///
    /// PCM frames leave `decoder` untouched. Stereo frames return no samples
    /// and leave `decoder` untouched. The decoder's own `nibbleOrder` is not
    /// used: the Kiwi order (low first) is always applied.
    public func decodeSamples(using decoder: inout IMAADPCMDecoder) -> [Int16] {
        if isStereo {
            return []
        }
        if isCompressed {
            var output: [Int16] = []
            output.reserveCapacity(payload.count * 2)
            for byte in payload {
                output.append(decoder.decode(nibble: byte & 0x0F))
                output.append(decoder.decode(nibble: byte >> 4))
            }
            return output
        }
        if flags.contains(.littleEndian) {
            return PCM.int16LittleEndian(payload)
        }
        return PCM.int16BigEndian(payload)
    }
}

/// The result of parsing an SND message.
public enum SNDParseResult: Sendable, Equatable {
    /// A mono frame, ready to decode.
    case mono(SNDFrame)
    /// A stereo / IQ frame (flag 0x08). The client skips these without
    /// touching the ADPCM decoder (spec §6.5).
    case stereo(SNDFrame)
    /// Starts with `SND` but is shorter than the 10-byte header. Rejected.
    case tooShort(length: Int)
    /// Does not start with `SND`.
    case notSND
}
