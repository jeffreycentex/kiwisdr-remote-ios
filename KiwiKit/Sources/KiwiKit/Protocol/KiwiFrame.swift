import Foundation

/// Top-level dispatch on the 3-byte tag (spec §1.4, §5.5).
public enum KiwiFrame: Sendable, Equatable {
    /// `MSG`.
    case message(KiwiServerMessage)
    /// `SND`.
    case sound(SNDParseResult)
    /// `W/F`, `EXT` or anything else; ignored. `tag` is the first three
    /// bytes as text (or fewer, for a very short message).
    case ignored(tag: String)

    public static func parse(_ bytes: [UInt8]) -> KiwiFrame {
        if let message = KiwiServerMessage(frame: bytes) {
            return .message(message)
        }
        let result = SNDFrame.parse(bytes)
        if result != .notSND {
            return .sound(result)
        }
        return .ignored(tag: String(decoding: bytes.prefix(3), as: UTF8.self))
    }

    public static func parse(_ data: Data) -> KiwiFrame {
        parse([UInt8](data))
    }
}
