/// Percent-encoding used on the Kiwi command line (spec §3.2).
public enum KiwiEncoding {

    private static let hexDigits: [Character] = Array("0123456789ABCDEF")

    /// Returns true for the bytes left unchanged: `A`-`Z`, `a`-`z`, `0`-`9`,
    /// `-`, `.`, `_`, `~`.
    public static func isUnreserved(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E:
            return true
        default:
            return false
        }
    }

    /// Percent-encodes `string` as UTF-8: unreserved bytes are kept, every
    /// other byte becomes `%` plus two upper-case hex digits. Space becomes
    /// `%20`, never `+`.
    public static func percentEncode(_ string: String) -> String {
        var output = ""
        output.reserveCapacity(string.utf8.count)
        for byte in string.utf8 {
            if isUnreserved(byte) {
                output.append(Character(Unicode.Scalar(byte)))
            } else {
                output.append("%")
                output.append(hexDigits[Int(byte >> 4)])
                output.append(hexDigits[Int(byte & 0x0F)])
            }
        }
        return output
    }

    /// Decodes `%XX` sequences. Hex digits are accepted in either case
    /// (real servers send lower case such as `%3a`). A `%` not followed by two
    /// hex digits is kept literally, and invalid UTF-8 is repaired with U+FFFD,
    /// so this never fails. `+` is not treated as a space.
    public static func percentDecode(_ string: String) -> String {
        let input = Array(string.utf8)
        guard input.contains(0x25) else { return string }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(input.count)
        var index = 0
        while index < input.count {
            let byte = input[index]
            if byte == 0x25, index + 2 < input.count,
               let high = hexValue(input[index + 1]),
               let low = hexValue(input[index + 2]) {
                bytes.append(high << 4 | low)
                index += 3
            } else {
                bytes.append(byte)
                index += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }
}
