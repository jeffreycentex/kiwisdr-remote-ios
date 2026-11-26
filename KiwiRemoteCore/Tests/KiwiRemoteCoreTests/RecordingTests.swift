import XCTest
import KiwiKit
@testable import KiwiRemoteCore

final class RecordingTests: XCTestCase {

    /// 2026-11-26 14:30:12 UTC.
    private let date = Date(timeIntervalSince1970: 1_795_703_412)

    // MARK: RecordingFormat

    func testRecordingFormat() throws {
        XCTAssertEqual(RecordingFormat.allCases, [.wav, .m4a])
        XCTAssertEqual(RecordingFormat.wav.id, "wav")
        XCTAssertEqual(RecordingFormat.m4a.id, "m4a")
        XCTAssertEqual(RecordingFormat.wav.fileExtension, "wav")
        XCTAssertEqual(RecordingFormat.m4a.fileExtension, "m4a")
        XCTAssertEqual(RecordingFormat.wav.label, "WAV (lossless)")
        XCTAssertEqual(RecordingFormat.m4a.label, "M4A (AAC)")
        XCTAssertEqual(RecordingFormat(rawValue: "m4a"), .m4a)
        XCTAssertNil(RecordingFormat(rawValue: "flac"))
        let data = try JSONEncoder().encode([RecordingFormat.m4a])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["m4a"]"#)
    }

    // MARK: RecordingName

    func testNameWithReceiver() {
        XCTAssertEqual(
            RecordingName.make(date: date, frequencyKHz: 10_000, mode: .am,
                               receiverName: "N5SNT New Braunfels, TX!", format: .wav),
            "2026-11-26_143012Z_10000.000kHz_AM_N5SNT-New-Braunfels-TX.wav"
        )
    }

    func testNameWithoutReceiver() {
        XCTAssertEqual(
            RecordingName.make(date: date, frequencyKHz: 10_000, mode: .am, receiverName: nil, format: .wav),
            "2026-11-26_143012Z_10000.000kHz_AM.wav"
        )
        XCTAssertEqual(
            RecordingName.make(date: date, frequencyKHz: 10_000, mode: .am, receiverName: "", format: .wav),
            "2026-11-26_143012Z_10000.000kHz_AM.wav"
        )
        XCTAssertEqual(
            RecordingName.make(date: date, frequencyKHz: 10_000, mode: .am, receiverName: " !?–… ", format: .m4a),
            "2026-11-26_143012Z_10000.000kHz_AM.m4a"
        )
    }

    func testNameModesFrequenciesAndFormat() {
        XCTAssertEqual(
            RecordingName.make(date: date, frequencyKHz: 7074.5, mode: .usb, receiverName: "Home", format: .m4a),
            "2026-11-26_143012Z_7074.500kHz_USB_Home.m4a"
        )
        XCTAssertEqual(
            RecordingName.make(date: date, frequencyKHz: 14_074.0004, mode: .fmn, receiverName: nil, format: .wav),
            "2026-11-26_143012Z_14074.000kHz_FMN.wav"
        )
        XCTAssertEqual(
            RecordingName.make(date: date, frequencyKHz: 144_200.25, mode: .lsb, receiverName: nil, format: .wav),
            "2026-11-26_143012Z_144200.250kHz_LSB.wav"
        )
        let labels = KiwiMode.allCases.map {
            RecordingName.make(date: date, frequencyKHz: 1, mode: $0, receiverName: nil, format: .wav)
        }
        XCTAssertEqual(labels, [
            "2026-11-26_143012Z_1.000kHz_USB.wav",
            "2026-11-26_143012Z_1.000kHz_LSB.wav",
            "2026-11-26_143012Z_1.000kHz_AM.wav",
            "2026-11-26_143012Z_1.000kHz_AMN.wav",
            "2026-11-26_143012Z_1.000kHz_AMW.wav",
            "2026-11-26_143012Z_1.000kHz_FMN.wav",
        ])
    }

    func testTimestampIsUTCAndZeroPadded() {
        // 2027-01-02 03:04:05 UTC.
        let early = Date(timeIntervalSince1970: 1_798_859_045)
        XCTAssertEqual(RecordingName.timestamp(early), "2027-01-02_030405Z")
        XCTAssertEqual(RecordingName.timestamp(date), "2026-11-26_143012Z")
    }

    func testSanitize() {
        XCTAssertEqual(RecordingName.sanitize("N5SNT New Braunfels, TX!"), "N5SNT-New-Braunfels-TX")
        XCTAssertEqual(RecordingName.sanitize("--a -- b--"), "a-b")
        XCTAssertEqual(RecordingName.sanitize("Zürich – Ünterwald"), "Z-rich-nterwald")
        XCTAssertEqual(RecordingName.sanitize("📡 Kiwi 2 📡"), "Kiwi-2")
        XCTAssertEqual(RecordingName.sanitize("ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghij"),
                       "ABCDEFGHIJKLMNOPQRSTUVWXYZ-abcde")
        // Truncation that ends on a separator drops it.
        XCTAssertEqual(RecordingName.sanitize("ABCDEFGHIJKLMNOPQRSTUVWXYZabcde fgh"),
                       "ABCDEFGHIJKLMNOPQRSTUVWXYZabcde")
        XCTAssertEqual(RecordingName.sanitize(String(repeating: "x", count: 40)).count, 32)
        XCTAssertEqual(RecordingName.sanitize(""), "")
    }

    // MARK: Countdown

    func testCountdown() {
        XCTAssertEqual(Countdown.text(remaining: 0), "0:00")
        XCTAssertEqual(Countdown.text(remaining: 0.2), "0:01")
        XCTAssertEqual(Countdown.text(remaining: 1), "0:01")
        XCTAssertEqual(Countdown.text(remaining: 59.4), "1:00")
        XCTAssertEqual(Countdown.text(remaining: 60), "1:00")
        XCTAssertEqual(Countdown.text(remaining: 61), "1:01")
        XCTAssertEqual(Countdown.text(remaining: 599), "9:59")
        XCTAssertEqual(Countdown.text(remaining: 3599), "59:59")
        XCTAssertEqual(Countdown.text(remaining: 3599.5), "1:00:00")
        XCTAssertEqual(Countdown.text(remaining: 3600), "1:00:00")
        XCTAssertEqual(Countdown.text(remaining: 3661), "1:01:01")
        XCTAssertEqual(Countdown.text(remaining: 7322), "2:02:02")
        XCTAssertEqual(Countdown.text(remaining: 36_000), "10:00:00")
        XCTAssertEqual(Countdown.text(remaining: -5), "0:00")
        XCTAssertEqual(Countdown.text(remaining: -0.2), "0:00")
        XCTAssertEqual(Countdown.text(remaining: .nan), "0:00")
    }
}
