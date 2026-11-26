import KiwiKit

extension KiwiMode {
    /// The order of the mode picker, as on the desktop.
    static let pickerOrder: [KiwiMode] = [.usb, .lsb, .am, .amn, .amw, .fmn]

    /// Short button label: "USB", "LSB", "AM", "AMN", "AMW", "FMN".
    var uiLabel: String {
        switch self {
        case .usb: return "USB"
        case .lsb: return "LSB"
        case .am: return "AM"
        case .amn: return "AMN"
        case .amw: return "AMW"
        case .fmn: return "FMN"
        }
    }
}
