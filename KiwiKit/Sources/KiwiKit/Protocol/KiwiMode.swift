/// The demodulation modes the client offers (spec §4.4).
public enum KiwiMode: String, Sendable, CaseIterable, Codable, Hashable {
    case usb
    case lsb
    case am
    case amn
    case amw
    case fmn

    /// The `<m>` value of `SET mod=<m> ...`, lower case. FMN (narrow FM) is
    /// `nnfm` on the wire, not `nbfm`.
    public var wireName: String {
        switch self {
        case .usb: return "usb"
        case .lsb: return "lsb"
        case .am: return "am"
        case .amn: return "amn"
        case .amw: return "amw"
        case .fmn: return "nnfm"
        }
    }

    /// Looks a mode up by its wire name (case-insensitive).
    public init?(wireName: String) {
        let name = wireName.lowercased()
        guard let mode = KiwiMode.allCases.first(where: { $0.wireName == name }) else {
            return nil
        }
        self = mode
    }

    /// The default bandwidth `W` in Hz (spec §4.4 table).
    public var defaultBandwidthHz: Int {
        switch self {
        case .usb: return 2800
        case .lsb: return 2800
        case .am: return 9800
        case .amn: return 5000
        case .amw: return 12_000
        case .fmn: return 6000
        }
    }

    /// True for USB and LSB, whose passband sits on one side of the carrier.
    public var isSideband: Bool {
        self == .usb || self == .lsb
    }

    /// The passband for this mode's default bandwidth.
    public var defaultPassband: Passband {
        Passband(mode: self, bandwidthHz: nil)
    }
}

/// Passband edges in Hz relative to the tuned carrier, as sent in
/// `low_cut=` and `high_cut=` (spec §4.4).
public struct Passband: Sendable, Equatable, Hashable, Codable {

    /// Allowed bandwidth `W`, in Hz. Values outside are clamped.
    public static let bandwidthRangeHz: ClosedRange<Int> = 100...12_000

    /// The fixed inner edge of the SSB passband, in Hz.
    public static let sidebandInnerEdgeHz = 200

    /// Lower edge, Hz (signed).
    public var lowHz: Int
    /// Upper edge, Hz (signed).
    public var highHz: Int

    /// Creates a passband from explicit edges. No clamping is applied.
    public init(lowHz: Int, highHz: Int) {
        self.lowHz = lowHz
        self.highHz = highHz
    }

    /// Creates the passband for `mode` and bandwidth `bandwidthHz`
    /// (see `edges(mode:bandwidthHz:)`).
    public init(mode: KiwiMode, bandwidthHz: Int?) {
        self = Passband.edges(mode: mode, bandwidthHz: bandwidthHz)
    }

    /// The bandwidth actually used: `nil`, zero or negative means the mode's
    /// default; anything else is clamped to `bandwidthRangeHz`.
    public static func effectiveBandwidthHz(_ bandwidthHz: Int?, mode: KiwiMode) -> Int {
        guard let width = bandwidthHz, width > 0 else {
            return mode.defaultBandwidthHz
        }
        return min(max(width, bandwidthRangeHz.lowerBound), bandwidthRangeHz.upperBound)
    }

    /// Passband edges per spec §4.4:
    /// - USB: `200 ... 200 + W`
    /// - LSB: `-(200 + W) ... -200`
    /// - AM, AMN, AMW, FMN: `-floor(W/2) ... +floor(W/2)`
    public static func edges(mode: KiwiMode, bandwidthHz: Int?) -> Passband {
        let width = effectiveBandwidthHz(bandwidthHz, mode: mode)
        switch mode {
        case .usb:
            return Passband(lowHz: sidebandInnerEdgeHz, highHz: sidebandInnerEdgeHz + width)
        case .lsb:
            return Passband(lowHz: -(sidebandInnerEdgeHz + width), highHz: -sidebandInnerEdgeHz)
        case .am, .amn, .amw, .fmn:
            // width is always positive here, so integer division is floor.
            let half = width / 2
            return Passband(lowHz: -half, highHz: half)
        }
    }

    /// `highHz - lowHz`.
    public var widthHz: Int {
        highHz - lowHz
    }
}
