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

    // MARK: Phase 2/3 fields

    func testNewFieldDefaults() {
        let settings = ReceiverSettings()
        XCTAssertEqual(settings.favorites, [])
        XCTAssertNil(settings.receiverName)
        XCTAssertEqual(settings.dsp, DSPSettings())
        XCTAssertEqual(settings.recordingFormat, .wav)
        XCTAssertEqual(settings.volume, 0.8)
    }

    private func sampleWithNewFields() -> ReceiverSettings {
        var settings = sample()
        settings.favorites = [
            FavoriteReceiver(id: "3408e159c879", name: "N5SNT", address: "http://newbraunfels.proxy.kiwisdr.com:80"),
            FavoriteReceiver(id: "manual:10.0.99.161:8073", name: "Home", address: "10.0.99.161:8073"),
        ]
        settings.receiverName = "0-30 MHz SDR New Braunfels TX N5SNT"
        settings.dsp.noiseBlanker = true
        settings.dsp.notchHz = 1234
        settings.recordingFormat = .m4a
        settings.volume = 0.35
        return settings
    }

    func testRoundTripWithNewFields() throws {
        let settings = sampleWithNewFields()
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(ReceiverSettings.self, from: data), settings)

        let store = SettingsStore(defaults: userDefaults, key: "settings")
        store.save(settings)
        XCTAssertEqual(store.load(), settings)
    }

    func testDecodesOldSettingsJSON() throws {
        // As written by the Phase 1 app: no new fields.
        let json = #"""
        {"address":"10.0.99.161:8073","identityName":"tester","compression":false,"frequencyKHz":7074.5,
         "modeWireName":"usb","tuningStep":100,
         "presets":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"FT8","frequencyKHz":7074}]}
        """#
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.address, "10.0.99.161:8073")
        XCTAssertEqual(decoded.identityName, "tester")
        XCTAssertFalse(decoded.compression)
        XCTAssertEqual(decoded.frequencyKHz, 7074.5)
        XCTAssertEqual(decoded.mode, .usb)
        XCTAssertEqual(decoded.tuningStep, .hz100)
        XCTAssertEqual(decoded.presets.map(\.name), ["FT8"])
        XCTAssertEqual(decoded.presets.first?.id, UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        // New fields take their defaults.
        XCTAssertEqual(decoded.favorites, [])
        XCTAssertNil(decoded.receiverName)
        XCTAssertEqual(decoded.dsp, DSPSettings())
        XCTAssertEqual(decoded.recordingFormat, .wav)
        XCTAssertEqual(decoded.volume, 0.8)
    }

    func testPresetsDecodeElementByElement() throws {
        let json = #"""
        {"presets":[
          {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"A","frequencyKHz":7074},
          {"name":"no id","frequencyKHz":5000},
          {"id":"7F9619FF-8B86-D011-B42D-00C04FC964FF","name":"B","frequencyKHz":"x"},
          42,
          {"id":"8F9619FF-8B86-D011-B42D-00C04FC964FF","name":"C","frequencyKHz":10000}
        ]}
        """#
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.presets.map(\.name), ["A", "C"])
        XCTAssertEqual(decoded.presets.map(\.frequencyKHz), [7074, 10000])
    }

    func testPresetsAllBadFallBackToDefaults() throws {
        let json = #"{"presets":[{"name":"x"},7,"y"]}"#
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.presets, QuickTuneFile.defaults)
    }

    func testPresetsEmptyStaysEmpty() throws {
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(#"{"presets":[]}"#.utf8))
        XCTAssertEqual(decoded.presets, [])
    }

    func testPresetsNotAnArrayFallBackToDefaults() throws {
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(#"{"presets":"x"}"#.utf8))
        XCTAssertEqual(decoded.presets, QuickTuneFile.defaults)
    }

    func testTolerantDecodingOfNewFields() throws {
        let json = #"""
        {"address":"a:8073",
         "favorites":[{"id":"x","name":"X","address":"http://x:80"},{"id":"broken"}],
         "receiverName":5,"dsp":"loud","recordingFormat":"flac","volume":1.5}
        """#
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.address, "a:8073")
        XCTAssertEqual(decoded.favorites, [FavoriteReceiver(id: "x", name: "X", address: "http://x:80")])
        XCTAssertNil(decoded.receiverName)
        XCTAssertEqual(decoded.dsp, DSPSettings())
        XCTAssertEqual(decoded.recordingFormat, .wav)
        XCTAssertEqual(decoded.volume, 0.8)
    }

    func testVolumeBounds() throws {
        for (text, expected) in [("0", 0.0), ("1", 1.0), ("0.5", 0.5), ("-0.1", 0.8), ("\"x\"", 0.8)] {
            let json = "{\"volume\":\(text)}"
            let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(json.utf8))
            XCTAssertEqual(decoded.volume, expected, json)
        }
    }

    func testPartialDSPKeepsOtherDefaults() throws {
        let json = #"{"dsp":{"autoNotch":true,"bandpassHighHz":3000}}"#
        let decoded = try JSONDecoder().decode(ReceiverSettings.self, from: Data(json.utf8))
        var expected = DSPSettings()
        expected.autoNotch = true
        expected.bandpassHighHz = 3000
        XCTAssertEqual(decoded.dsp, expected)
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
