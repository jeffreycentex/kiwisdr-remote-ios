import XCTest
import KiwiKit
@testable import KiwiRemoteCore

final class SettingsTests: XCTestCase {

    private var suiteName = ""
    private var userDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "KiwiRemoteCoreTests.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        userDefaults?.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        super.tearDown()
    }

    // MARK: ReceiverSettings

    func testDefaults() {
        let settings = ReceiverSettings()
        XCTAssertEqual(settings.address, "")
        XCTAssertEqual(settings.identityName, "kiwiremote-ios")
        XCTAssertTrue(settings.compression)
        XCTAssertEqual(settings.frequencyKHz, 10000)
        XCTAssertEqual(settings.modeWireName, "am")
        XCTAssertEqual(settings.mode, .am)
        XCTAssertEqual(settings.tuningStep, .khz1)
        XCTAssertEqual(settings.presets, QuickTuneFile.defaults)
    }

    func testModeAccessor() {
        var settings = ReceiverSettings()
        settings.mode = .fmn
        XCTAssertEqual(settings.modeWireName, "nnfm")
        XCTAssertEqual(settings.mode, .fmn)
        settings.modeWireName = "USB"
        XCTAssertEqual(settings.mode, .usb)
        settings.modeWireName = "bogus"
        XCTAssertEqual(settings.mode, .am)
    }

    private func sample() -> ReceiverSettings {
        var settings = ReceiverSettings()
        settings.address = "10.0.99.161:8073"
        settings.identityName = "tester"
        settings.compression = false
        settings.frequencyKHz = 7074.5
        settings.mode = .usb
        settings.tuningStep = .hz100
        settings.presets = [QuickTunePreset(name: "FT8", frequencyKHz: 7074)]
        return settings
    }

    func testCodableRoundTrip() throws {
        let settings = sample()
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: data)
        XCTAssertEqual(decoded, settings)
    }

    func testTolerantDecodingOfMissingFields() throws {
        let json = #"{"address":"kiwi.example:8073","frequencyKHz":7074,"futureField":42}"#
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(json.utf8))
        var expected = ReceiverSettings()
        expected.address = "kiwi.example:8073"
        expected.frequencyKHz = 7074
        XCTAssertEqual(decoded, expected)
    }

    func testTolerantDecodingOfBadFieldValue() throws {
        let json = #"{"address":"a:8073","tuningStep":7,"compression":"yes"}"#
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.address, "a:8073")
        XCTAssertEqual(decoded.tuningStep, .khz1)
        XCTAssertTrue(decoded.compression)
    }

    func testEmptyObjectDecodesToDefaults() throws {
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded, ReceiverSettings())
    }

    // MARK: SettingsStore

    func testStoreMissingReturnsDefaults() {
        let store = SettingsStore(defaults: userDefaults, key: "settings")
        XCTAssertEqual(store.load(), ReceiverSettings())
    }

    func testStoreRoundTrip() {
        let store = SettingsStore(defaults: userDefaults, key: "settings")
        let settings = sample()
        store.save(settings)
        XCTAssertEqual(store.load(), settings)
        XCTAssertNotNil(userDefaults.data(forKey: "settings"))

        // A second store on the same defaults sees the same value.
        XCTAssertEqual(SettingsStore(defaults: userDefaults, key: "settings").load(), settings)
    }

    func testStoreCorruptDataReturnsDefaults() {
        userDefaults.set(Data("not json".utf8), forKey: "settings")
        let store = SettingsStore(defaults: userDefaults, key: "settings")
        XCTAssertEqual(store.load(), ReceiverSettings())

        userDefaults.set(Data("[1,2,3]".utf8), forKey: "settings")
        XCTAssertEqual(store.load(), ReceiverSettings())
    }

    func testStoreWrongTypeReturnsDefaults() {
        userDefaults.set("a string", forKey: "settings")
        let store = SettingsStore(defaults: userDefaults, key: "settings")
        XCTAssertEqual(store.load(), ReceiverSettings())
    }
}
