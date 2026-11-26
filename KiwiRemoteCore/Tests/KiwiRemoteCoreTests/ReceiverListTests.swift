import XCTest
import KiwiKit
@testable import KiwiRemoteCore

final class ReceiverListTests: XCTestCase {

    // MARK: Fixture

    private func fixtureText() throws -> String {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: "kiwisdr_com_sample", withExtension: "js", subdirectory: "Fixtures"),
            "Fixture missing from the test bundle"
        )
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func fixtureReceivers() throws -> [PublicReceiver] {
        try ReceiverListParser.parse(fixtureText()).receivers
    }

    private func receiver(_ id: String, in receivers: [PublicReceiver],
                          file: StaticString = #filePath, line: UInt = #line) throws -> PublicReceiver {
        try XCTUnwrap(receivers.first { $0.id == id }, "No receiver \(id)", file: file, line: line)
    }

    // MARK: Parser on the trimmed real fixture

    func testParsesFixture() throws {
        let result = try ReceiverListParser.parse(fixtureText())
        XCTAssertEqual(result.generatedAt, "Thu Nov 26 09:00:03 2026")
        XCTAssertEqual(result.receivers.map(\.id),
                       ["40bd32c8d849", "883f4a9a96dd", "3408e159c879", "9006f25fd71f", "985dad7f1502", "9006f21a632f"])
    }

    func testN5SNTEntry() throws {
        let n5snt = try receiver("3408e159c879", in: fixtureReceivers())
        XCTAssertEqual(n5snt.name, "0-30 MHz SDR New Braunfels TX N5SNT")
        XCTAssertEqual(n5snt.url, "http://newbraunfels.proxy.kiwisdr.com")
        XCTAssertEqual(n5snt.host, "newbraunfels.proxy.kiwisdr.com")
        XCTAssertEqual(n5snt.port, 80)
        XCTAssertFalse(n5snt.useTLS)
        XCTAssertEqual(n5snt.location, GeoPoint(latitude: 29.67, longitude: -98.12))
        XCTAssertEqual(n5snt.grid, "EL09wq")
        XCTAssertEqual(n5snt.locationText, "New Braunfels, TX")
        XCTAssertEqual(n5snt.users, 3)
        XCTAssertEqual(n5snt.usersMax, 3)
        XCTAssertTrue(n5snt.isFull)
        XCTAssertEqual(n5snt.snr, 31)
        XCTAssertEqual(n5snt.snrHF, 19)
        XCTAssertEqual(n5snt.antenna, "Loop On Ground")
        XCTAssertEqual(n5snt.bandLowHz, 0)
        XCTAssertEqual(n5snt.bandHighHz, 30_000_000)
        XCTAssertEqual(n5snt.frequencyOffsetKHz, 0)
        XCTAssertEqual(n5snt.softwareVersion, "KiwiSDR_v1.902")
        XCTAssertEqual(n5snt.updated, "Thursday, 26-Nov-2026 08:15:56 GMT")
        XCTAssertEqual(n5snt.addressText, "http://newbraunfels.proxy.kiwisdr.com:80")
    }

    func testExplicitPortAndEscapedQuotes() throws {
        let entry = try receiver("40bd32c8d849", in: fixtureReceivers())
        XCTAssertEqual(entry.host, "kiwijo53cn.ddnss.org")
        XCTAssertEqual(entry.port, 8073)
        XCTAssertFalse(entry.useTLS)
        XCTAssertEqual(entry.addressText, "http://kiwijo53cn.ddnss.org:8073")
        XCTAssertEqual(entry.antenna, #"Different antennas and HEROS Preselector in extension \"shack_control\""#)
        XCTAssertEqual(entry.users, 1)
        XCTAssertEqual(entry.usersMax, 2)
        XCTAssertFalse(entry.isFull)
    }

    func testHTTPSEntry() throws {
        let entry = try receiver("985dad7f1502", in: fixtureReceivers())
        XCTAssertTrue(entry.useTLS)
        XCTAssertEqual(entry.host, "kwsdr.db0nas.de")
        XCTAssertEqual(entry.port, 443)
        XCTAssertEqual(entry.grid, "JO53HO21")
        XCTAssertEqual(entry.addressText, "https://kwsdr.db0nas.de:443")
    }

    func testZeroLocationAndMissingGrid() throws {
        let entry = try receiver("9006f25fd71f", in: fixtureReceivers())
        XCTAssertNil(entry.location)
        XCTAssertNil(entry.grid)
        XCTAssertEqual(entry.locationText, "Belp")
    }

    func testTransverterEntry() throws {
        let entry = try receiver("883f4a9a96dd", in: fixtureReceivers())
        XCTAssertEqual(entry.frequencyOffsetKHz, 110_000)
        XCTAssertEqual(entry.bandLowHz, 110_000_000)
        XCTAssertEqual(entry.bandHighHz, 142_000_000)
        XCTAssertEqual(entry.snr, 21)
        XCTAssertEqual(entry.snrHF, 0)
        // The list gives the bands in displayed frequencies.
        XCTAssertTrue(entry.covers(frequencyKHz: 120_000))
        XCTAssertFalse(entry.covers(frequencyKHz: 10_000))
        XCTAssertEqual(entry.frequencyRange, FrequencyRange(lowKHz: 110_001, highKHz: 142_000))
    }

    // MARK: Parser on hand-written input

    func testTrailingCommasOutsideStringsOnly() throws {
        let text = """
        // File generation timestamp:   Thu Nov 26 09:00:03 2026  \r
        var x = [
          {"id":"a","url":"http://a.example","name":"x, ]","antenna":"q\\",}","snr":"1",},
          {"id":"b","url":"http://b.example:8074",} ,
        ]
        ;
        """
        let result = try ReceiverListParser.parse(text)
        XCTAssertEqual(result.generatedAt, "Thu Nov 26 09:00:03 2026")
        XCTAssertEqual(result.receivers.map(\.id), ["a", "b"])
        XCTAssertEqual(result.receivers[0].name, "x, ]")
        XCTAssertEqual(result.receivers[0].antenna, "q\",}")
        XCTAssertEqual(result.receivers[1].port, 8074)
    }

    func testRemovingTrailingCommasStateMachine() {
        let input = Array(#"[{"a":"\\,]","c":"\",}","b":[1,2,],},]"#.utf8)
        let output = ReceiverListParser.removingTrailingCommas(input[...])
        XCTAssertEqual(String(decoding: output, as: UTF8.self), #"[{"a":"\\,]","c":"\",}","b":[1,2]}]"#)
    }

    func testNoArray() {
        XCTAssertThrowsError(try ReceiverListParser.parse("// nothing here\nvar x = ;")) { error in
            XCTAssertEqual(error as? ReceiverListError, .noArray)
        }
        XCTAssertThrowsError(try ReceiverListParser.parse("] backwards [")) { error in
            XCTAssertEqual(error as? ReceiverListError, .noArray)
        }
    }

    func testMalformed() {
        XCTAssertThrowsError(try ReceiverListParser.parse(#"[{"id":"a" "url":"x"}]"#)) { error in
            guard case .malformed(_)? = error as? ReceiverListError else {
                return XCTFail("Expected malformed, got \(error)")
            }
        }
    }

    func testNoTimestampIsNil() throws {
        let result = try ReceiverListParser.parse("[]")
        XCTAssertNil(result.generatedAt)
        XCTAssertEqual(result.receivers, [])
    }

    func testSkipsEntriesWithoutIdOrUsableURL() throws {
        let text = """
        [
          {"id":"","url":"http://a.example"},
          {"url":"http://a.example"},
          {"id":"ftp","url":"ftp://a.example"},
          {"id":"nohost","url":"http://"},
          {"id":"junk","url":"not a url"},
          {"id":"badport","url":"http://a.example:0"},
          "not an object",
          {"id":"ok","url":"HTTPS://Ok.Example"},
        ]
        """
        let receivers = try ReceiverListParser.parse(text).receivers
        XCTAssertEqual(receivers.map(\.id), ["ok"])
        XCTAssertTrue(receivers[0].useTLS)
        XCTAssertEqual(receivers[0].port, 443)
    }

    func testDefaultsAndTolerantFields() throws {
        let text = """
        [
          {"id":"a","url":"http://a.example","users":" 2 ","users_max":"x","snr":" 7 ","bands":"bad",
           "freq_offset":"junk","gps":"(91, 0)","grid":"  "},
          {"id":"b","url":"http://b.example","snr":"","bands":" 10000 - 32000000 ","freq_offset":" -0.010 ",
           "gps":" 29.67 , -98.12 "},
          {"id":"c","url":"http://c.example","users":3,"users_max":8.0,"snr":"12, x","online":true,"extra":null}
        ]
        """
        let receivers = try ReceiverListParser.parse(text).receivers
        XCTAssertEqual(receivers.count, 3)

        let a = receivers[0]
        XCTAssertEqual(a.users, 2)
        XCTAssertEqual(a.usersMax, 0)
        XCTAssertFalse(a.isFull)
        XCTAssertEqual(a.snr, 7)
        XCTAssertNil(a.snrHF)
        XCTAssertEqual(a.bandLowHz, 0)
        XCTAssertEqual(a.bandHighHz, 30_000_000)
        XCTAssertEqual(a.frequencyOffsetKHz, 0)
        XCTAssertNil(a.location)
        XCTAssertNil(a.grid)
        XCTAssertEqual(a.name, "a.example")
        XCTAssertEqual(a.antenna, "")
        XCTAssertEqual(a.softwareVersion, "")

        let b = receivers[1]
        XCTAssertNil(b.snr)
        XCTAssertNil(b.snrHF)
        XCTAssertEqual(b.bandLowHz, 10_000)
        XCTAssertEqual(b.bandHighHz, 32_000_000)
        XCTAssertEqual(b.frequencyOffsetKHz, -0.01, accuracy: 1e-12)
        XCTAssertEqual(b.location, GeoPoint(latitude: 29.67, longitude: -98.12))

        let c = receivers[2]
        XCTAssertEqual(c.users, 3)
        XCTAssertEqual(c.usersMax, 8)
        XCTAssertEqual(c.snr, 12)
        XCTAssertNil(c.snrHF)
    }

    func testIPv6URL() throws {
        let text = #"[{"id":"v6","url":"http://[2001:db8::1]:8073"},{"id":"v6b","url":"https://[::1]"}]"#
        let receivers = try ReceiverListParser.parse(text).receivers
        XCTAssertEqual(receivers.count, 2)
        XCTAssertEqual(receivers[0].host, "2001:db8::1")
        XCTAssertEqual(receivers[0].port, 8073)
        XCTAssertEqual(receivers[0].addressText, "http://[2001:db8::1]:8073")
        XCTAssertEqual(receivers[1].host, "::1")
        XCTAssertEqual(receivers[1].port, 443)
        XCTAssertEqual(receivers[1].addressText, "https://[::1]:443")
    }

    // MARK: Full real file (docs/kiwisdr_com.js in the repo)

    func testParsesFullRealFile() throws {
        // Tests/KiwiRemoteCoreTests/<this file> → repo root.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // KiwiRemoteCoreTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // KiwiRemoteCore
            .deletingLastPathComponent()   // repo root
        let fileURL = repoRoot.appendingPathComponent("docs").appendingPathComponent("kiwisdr_com.js")
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw XCTSkip("\(fileURL.path) not found")
        }
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        let result = try ReceiverListParser.parse(text)

        XCTAssertGreaterThan(result.receivers.count, 800)
        XCTAssertTrue(result.receivers.allSatisfy { !$0.id.isEmpty })
        XCTAssertGreaterThanOrEqual(result.receivers.filter { $0.location != nil }.count, 800)
        XCTAssertNotNil(result.generatedAt)

        let ranked = ReceiverDirectory.rank(
            result.receivers,
            query: ReceiverQuery(origin: GeoPoint(latitude: 29.70, longitude: -98.12))
        )
        XCTAssertEqual(ranked.first?.id, "3408e159c879")
        XCTAssertEqual(ranked.first?.distanceKm ?? 0, 3.34, accuracy: 0.05)
    }

    // MARK: PublicReceiver

    private func make(id: String, name: String? = nil, host: String = "kiwi.example", port: Int = 8073,
                      useTLS: Bool = false, location: GeoPoint? = nil, grid: String? = nil,
                      locationText: String = "", users: Int = 0, usersMax: Int = 8, snr: Int? = nil,
                      antenna: String = "", bandLowHz: Int = 0, bandHighHz: Int = 30_000_000,
                      offsetKHz: Double = 0) -> PublicReceiver {
        PublicReceiver(id: id, name: name ?? id, url: "http://\(host):\(port)", host: host, port: port,
                       useTLS: useTLS, location: location, grid: grid, locationText: locationText,
                       users: users, usersMax: usersMax, snr: snr, snrHF: nil, antenna: antenna,
                       bandLowHz: bandLowHz, bandHighHz: bandHighHz, frequencyOffsetKHz: offsetKHz,
                       softwareVersion: "", updated: "")
    }

    func testIsFull() {
        XCTAssertFalse(make(id: "a", users: 0, usersMax: 8).isFull)
        XCTAssertFalse(make(id: "a", users: 7, usersMax: 8).isFull)
        XCTAssertTrue(make(id: "a", users: 8, usersMax: 8).isFull)
        XCTAssertTrue(make(id: "a", users: 9, usersMax: 8).isFull)
        XCTAssertFalse(make(id: "a", users: 0, usersMax: 0).isFull)
        XCTAssertFalse(make(id: "a", users: 3, usersMax: 0).isFull)
    }

    func testCovers() {
        let hf = make(id: "hf", bandLowHz: 10_000, bandHighHz: 30_000_000)
        XCTAssertTrue(hf.covers(frequencyKHz: 10))
        XCTAssertTrue(hf.covers(frequencyKHz: 7074))
        XCTAssertTrue(hf.covers(frequencyKHz: 30_000))
        XCTAssertFalse(hf.covers(frequencyKHz: 9.999))
        XCTAssertFalse(hf.covers(frequencyKHz: 30_000.001))
        XCTAssertFalse(hf.covers(frequencyKHz: .nan))

        // Baseband bands with an offset: displayed minus offset must lie within.
        let baseband = make(id: "xv", bandLowHz: 0, bandHighHz: 30_000_000, offsetKHz: 116_000)
        XCTAssertTrue(baseband.covers(frequencyKHz: 144_200))
        XCTAssertFalse(baseband.covers(frequencyKHz: 14_200))
        XCTAssertFalse(baseband.covers(frequencyKHz: 146_001))
        XCTAssertEqual(baseband.frequencyRange, FrequencyRange(lowKHz: 116_001, highKHz: 146_000))

        // Bands already in displayed frequencies (as in the real list).
        let displayed = make(id: "air", bandLowHz: 110_000_000, bandHighHz: 142_000_000, offsetKHz: 110_000)
        XCTAssertTrue(displayed.covers(frequencyKHz: 118_000))
        XCTAssertFalse(displayed.covers(frequencyKHz: 8_000))

        // A tiny negative offset (seen in the list) leaves the bands alone.
        let negative = make(id: "neg", bandLowHz: 300_000, bandHighHz: 30_000_000, offsetKHz: -0.01)
        XCTAssertTrue(negative.covers(frequencyKHz: 300))
        XCTAssertFalse(negative.covers(frequencyKHz: 299))
    }

    func testFrequencyRangeOfPlainReceiver() {
        XCTAssertEqual(make(id: "a").frequencyRange, FrequencyRange(lowKHz: 1, highKHz: 30_000))
        XCTAssertEqual(make(id: "a", bandLowHz: 1_800_000, bandHighHz: 32_000_000).frequencyRange,
                       FrequencyRange(lowKHz: 1800, highKHz: 32_000))
    }

    func testAddressText() {
        XCTAssertEqual(make(id: "a", host: "kiwi.example", port: 80).addressText, "http://kiwi.example:80")
        XCTAssertEqual(make(id: "a", host: "kiwi.example", port: 443, useTLS: true).addressText,
                       "https://kiwi.example:443")
        XCTAssertEqual(make(id: "a", host: "kiwi.example", port: 8075).addressText, "http://kiwi.example:8075")
        XCTAssertEqual(make(id: "a", host: "::1", port: 8073).addressText, "http://[::1]:8073")
    }

    func testAddressTextWorksWithKiwiServer() throws {
        let plain = try XCTUnwrap(KiwiServer(address: make(id: "a", host: "kiwi.example", port: 80).addressText))
        XCTAssertEqual(plain.host, "kiwi.example")
        XCTAssertEqual(plain.port, 80)
        XCTAssertFalse(plain.useTLS)

        let tls = try XCTUnwrap(KiwiServer(address: make(id: "a", port: 443, useTLS: true).addressText))
        XCTAssertEqual(tls.port, 443)
        XCTAssertTrue(tls.useTLS)

        let v6 = try XCTUnwrap(KiwiServer(address: make(id: "a", host: "::1", port: 8073).addressText))
        XCTAssertEqual(v6.host, "::1")
        XCTAssertEqual(v6.port, 8073)
    }

    // MARK: ReceiverDirectory

    func testRankByDistanceOnFixture() throws {
        let ranked = ReceiverDirectory.rank(
            try fixtureReceivers(),
            query: ReceiverQuery(origin: GeoPoint(latitude: 29.70, longitude: -98.12))
        )
        XCTAssertEqual(ranked.map(\.id),
                       ["3408e159c879", "9006f21a632f", "40bd32c8d849", "985dad7f1502", "883f4a9a96dd", "9006f25fd71f"])
        XCTAssertEqual(ranked[0].distanceKm ?? 0, 3.34, accuracy: 0.05)
        XCTAssertNil(ranked.last?.distanceKm)
        XCTAssertEqual(ranked[0].id, ranked[0].receiver.id)
    }

    func testRankWithoutOriginOnFixture() throws {
        let ranked = ReceiverDirectory.rank(try fixtureReceivers(), query: ReceiverQuery())
        // Free before full (N5SNT is full), then snr descending.
        XCTAssertEqual(ranked.map(\.id),
                       ["40bd32c8d849", "883f4a9a96dd", "9006f25fd71f", "985dad7f1502", "9006f21a632f", "3408e159c879"])
        XCTAssertTrue(ranked.allSatisfy { $0.distanceKm == nil })
    }

    func testRankTieBreaks() {
        let here = GeoPoint(latitude: 10, longitude: 10)
        let receivers = [
            make(id: "1", name: "Zulu", location: here, users: 8, usersMax: 8, snr: 30),
            make(id: "2", name: "bravo", location: here, snr: 5),
            make(id: "3", name: "Alpha", location: here, snr: 1),
            make(id: "4", name: "Nowhere", location: nil, snr: 50),
            make(id: "5", name: "Near", location: GeoPoint(latitude: 10, longitude: 10.5), snr: nil),
        ]
        let byDistance = ReceiverDirectory.rank(receivers, query: ReceiverQuery(origin: here))
        XCTAssertEqual(byDistance.map(\.id), ["3", "2", "1", "5", "4"])
        XCTAssertEqual(byDistance[0].distanceKm ?? -1, 0, accuracy: 1e-9)

        let bySNR = ReceiverDirectory.rank(receivers, query: ReceiverQuery())
        // Free: 4 (50), 2 (5), 3 (1), 5 (nil); then full 1.
        XCTAssertEqual(bySNR.map(\.id), ["4", "2", "3", "5", "1"])

        let sameSNR = [make(id: "b", name: "same", snr: 3), make(id: "a", name: "Same", snr: 3),
                       make(id: "c", name: "Other", snr: 3)]
        XCTAssertEqual(ReceiverDirectory.rank(sameSNR, query: ReceiverQuery()).map(\.id), ["c", "a", "b"])
    }

    func testFilters() throws {
        let receivers = try fixtureReceivers()
        func ids(_ query: ReceiverQuery) -> Set<String> {
            Set(ReceiverDirectory.rank(receivers, query: query).map(\.id))
        }
        let all = Set(receivers.map(\.id))
        XCTAssertEqual(ids(ReceiverQuery()), all)

        XCTAssertEqual(ids(ReceiverQuery(freeChannelsOnly: true)), all.subtracting(["3408e159c879"]))

        XCTAssertEqual(ids(ReceiverQuery(minimumSNR: 20)), ["40bd32c8d849", "883f4a9a96dd", "3408e159c879"])
        XCTAssertEqual(ids(ReceiverQuery(minimumSNR: 100)), [])

        XCTAssertEqual(ids(ReceiverQuery(frequencyKHz: 120_000)), ["883f4a9a96dd"])
        XCTAssertEqual(ids(ReceiverQuery(frequencyKHz: 10_000)), all.subtracting(["883f4a9a96dd"]))

        // Text: name, locationText, antenna, grid, host; case-insensitive.
        XCTAssertEqual(ids(ReceiverQuery(text: "HAMBURG")), ["40bd32c8d849"])
        XCTAssertEqual(ids(ReceiverQuery(text: "new braunfels, tx")), ["3408e159c879"])
        XCTAssertEqual(ids(ReceiverQuery(text: "mini-whip")), ["985dad7f1502"])
        XCTAssertEqual(ids(ReceiverQuery(text: "em64QR")), ["9006f21a632f"])
        XCTAssertEqual(ids(ReceiverQuery(text: "db0nas")), ["985dad7f1502"])
        XCTAssertEqual(ids(ReceiverQuery(text: "  loop ")), ["3408e159c879", "9006f21a632f"])
        XCTAssertEqual(ids(ReceiverQuery(text: "proxy.kiwisdr.com")),
                       ["883f4a9a96dd", "3408e159c879", "9006f25fd71f", "9006f21a632f"])
        XCTAssertEqual(ids(ReceiverQuery(text: "no such thing")), [])

        // Combined.
        XCTAssertEqual(ids(ReceiverQuery(text: "proxy", freeChannelsOnly: true, minimumSNR: 10,
                                         frequencyKHz: 7074)), ["9006f25fd71f"])
    }

    func testMinimumSNRWithNilSNR() {
        let receivers = [make(id: "nil", snr: nil), make(id: "low", snr: 0), make(id: "high", snr: 9)]
        XCTAssertEqual(Set(ReceiverDirectory.rank(receivers, query: ReceiverQuery(minimumSNR: 0)).map(\.id)),
                       ["nil", "low", "high"])
        XCTAssertEqual(ReceiverDirectory.rank(receivers, query: ReceiverQuery(minimumSNR: 1)).map(\.id), ["high"])
    }

    // MARK: Cache policy

    func testCachePolicy() {
        let policy = ReceiverListCachePolicy()
        XCTAssertEqual(policy.minimumInterval, .seconds(3600))
        XCTAssertEqual(policy.minimumForcedInterval, .seconds(300))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

        // (lastFetched, force, expected)
        let table: [(Date?, Bool, Bool)] = [
            (nil, false, true),
            (nil, true, true),
            (ago(0), false, false),
            (ago(0), true, false),
            (ago(299), true, false),
            (ago(300), true, true),
            (ago(301), true, true),
            (ago(300), false, false),
            (ago(3599), false, false),
            (ago(3600), false, true),
            (ago(7200), false, true),
            (ago(-60), false, true),   // in the future: clock moved back
        ]
        for (index, row) in table.enumerated() {
            XCTAssertEqual(policy.shouldRefresh(lastFetched: row.0, now: now, force: row.1), row.2, "row \(index)")
        }

        let custom = ReceiverListCachePolicy(minimumInterval: .milliseconds(1500), minimumForcedInterval: .seconds(1))
        XCTAssertFalse(custom.shouldRefresh(lastFetched: ago(1.4), now: now, force: false))
        XCTAssertTrue(custom.shouldRefresh(lastFetched: ago(1.5), now: now, force: false))
        XCTAssertTrue(custom.shouldRefresh(lastFetched: ago(1.0), now: now, force: true))
    }

    // MARK: Favorites

    func testFavoriteReceiver() throws {
        let n5snt = try receiver("3408e159c879", in: fixtureReceivers())
        let favorite = FavoriteReceiver(n5snt)
        XCTAssertEqual(favorite.id, "3408e159c879")
        XCTAssertEqual(favorite.name, "0-30 MHz SDR New Braunfels TX N5SNT")
        XCTAssertEqual(favorite.address, "http://newbraunfels.proxy.kiwisdr.com:80")

        let manual = FavoriteReceiver(id: "manual:10.0.99.161:8073", name: "Home", address: "10.0.99.161:8073")
        XCTAssertEqual(manual.id, "manual:10.0.99.161:8073")
        let data = try JSONEncoder().encode(manual)
        XCTAssertEqual(try JSONDecoder().decode(FavoriteReceiver.self, from: data), manual)
    }

    func testPublicReceiverCodableRoundTrip() throws {
        let receivers = try fixtureReceivers()
        let data = try JSONEncoder().encode(receivers)
        XCTAssertEqual(try JSONDecoder().decode([PublicReceiver].self, from: data), receivers)
    }
}
