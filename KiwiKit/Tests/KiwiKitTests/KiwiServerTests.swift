import Foundation
import XCTest
@testable import KiwiKit

final class KiwiServerTests: XCTestCase {

    // MARK: - URL (§1.2)

    func testPlainURL() {
        let server = KiwiServer(host: "kiwi.example.net")
        XCTAssertEqual(server.port, 8073)
        let url = server.url(timestamp: Date(timeIntervalSince1970: 1_795_700_000.9))
        XCTAssertEqual(url?.absoluteString, "ws://kiwi.example.net:8073/1795700000/SND")
    }

    func testTLSURLOmitsDefaultPort() {
        let server = KiwiServer(host: "kiwi.example.net", useTLS: true)
        XCTAssertEqual(server.port, 443)
        XCTAssertEqual(server.url(pathTimestamp: 1_795_700_000)?.absoluteString, "wss://kiwi.example.net/1795700000/SND")
        let custom = KiwiServer(host: "kiwi.example.net", port: 8443, useTLS: true)
        XCTAssertEqual(custom.url(pathTimestamp: 1)?.absoluteString, "wss://kiwi.example.net:8443/1/SND")
    }

    func testIPv6URLIsBracketed() {
        let server = KiwiServer(host: "[2001:db8::1]", port: 8073)
        XCTAssertEqual(server.host, "2001:db8::1")
        XCTAssertEqual(server.url(pathTimestamp: 42)?.absoluteString, "ws://[2001:db8::1]:8073/42/SND")
    }

    func testTimestampIsModulo2To32() {
        XCTAssertEqual(KiwiServer.urlTimestamp(for: Date(timeIntervalSince1970: 4_294_967_296 + 5)), 5)
        XCTAssertEqual(KiwiServer.urlTimestamp(for: Date(timeIntervalSince1970: 4_294_967_295)), UInt32.max)
        XCTAssertEqual(KiwiServer.urlTimestamp(for: Date(timeIntervalSince1970: 0)), 0)
    }

    func testEachAttemptGetsItsOwnTimestamp() {
        let server = KiwiServer(host: "k")
        XCTAssertNotEqual(
            server.url(timestamp: Date(timeIntervalSince1970: 100)),
            server.url(timestamp: Date(timeIntervalSince1970: 105))
        )
    }

    func testInvalidServerHasNoURL() {
        XCTAssertNil(KiwiServer(host: "").url(pathTimestamp: 1))
        XCTAssertNil(KiwiServer(host: "k", port: 0).url(pathTimestamp: 1))
        XCTAssertNil(KiwiServer(host: "k", port: 70_000).url(pathTimestamp: 1))
    }

    func testHasPasswordAndRedaction() {
        XCTAssertFalse(KiwiServer(host: "k").hasPassword)
        XCTAssertFalse(KiwiServer(host: "k", password: "").hasPassword)
        XCTAssertTrue(KiwiServer(host: "k", password: "p").hasPassword)
        XCTAssertTrue(KiwiServer(host: "k", exemptionPassword: "e").hasPassword)
        let secret = KiwiServer(host: "k", password: "hunter2", exemptionPassword: "swordfish")
        XCTAssertFalse(secret.description.contains("hunter2"))
        XCTAssertFalse(String(reflecting: secret).contains("swordfish"))
    }

    // MARK: - Address parsing (§1.1)

    func testAddressParsing() {
        XCTAssertEqual(KiwiAddress.parse("kiwi.example.net"), KiwiAddress(host: "kiwi.example.net", port: 8073, useTLS: false))
        XCTAssertEqual(KiwiAddress.parse(" kiwi.example.net:8074 "), KiwiAddress(host: "kiwi.example.net", port: 8074, useTLS: false))
        XCTAssertEqual(KiwiAddress.parse("HTTPS://kiwi.example.net/foo"), KiwiAddress(host: "kiwi.example.net", port: 443, useTLS: true))
        XCTAssertEqual(KiwiAddress.parse("wss://kiwi.example.net:8443"), KiwiAddress(host: "kiwi.example.net", port: 8443, useTLS: true))
        XCTAssertEqual(KiwiAddress.parse("http://kiwi:8073/"), KiwiAddress(host: "kiwi", port: 8073, useTLS: false))
        XCTAssertEqual(KiwiAddress.parse("ws://kiwi"), KiwiAddress(host: "kiwi", port: 8073, useTLS: false))
        XCTAssertEqual(KiwiAddress.parse("[::1]:8073"), KiwiAddress(host: "::1", port: 8073, useTLS: false))
        XCTAssertEqual(KiwiAddress.parse("[fe80::1]"), KiwiAddress(host: "fe80::1", port: 8073, useTLS: false))
        XCTAssertNil(KiwiAddress.parse(""))
        XCTAssertNil(KiwiAddress.parse("kiwi:0"))
        XCTAssertNil(KiwiAddress.parse("kiwi:65536"))
        XCTAssertNil(KiwiAddress.parse("kiwi:abc"))
        XCTAssertNil(KiwiAddress.parse("https://"))
        XCTAssertEqual(KiwiServer(address: "wss://kiwi.example.net")?.useTLS, true)
    }

    // MARK: - Redirects (§11.4)

    private let plain = KiwiEndpoint(host: "kiwi.example.net", port: 8073, useTLS: false)
    private let secure = KiwiEndpoint(host: "kiwi.example.net", port: 443, useTLS: true)

    func testMessageRedirectFollowedWithoutPassword() {
        XCTAssertEqual(
            KiwiRedirect.resolveMessageRedirect("http://other.example:8074/", from: plain, hasPassword: false),
            .follow(KiwiEndpoint(host: "other.example", port: 8074, useTLS: false))
        )
    }

    func testMessageRedirectPortRules() {
        // TLS unchanged, no port: keep current port.
        XCTAssertEqual(
            KiwiRedirect.resolveMessageRedirect("http://other.example/", from: plain, hasPassword: false),
            .follow(KiwiEndpoint(host: "other.example", port: 8073, useTLS: false))
        )
        // TLS changed, no port: 443.
        XCTAssertEqual(
            KiwiRedirect.resolveMessageRedirect("wss://other.example", from: plain, hasPassword: false),
            .follow(KiwiEndpoint(host: "other.example", port: 443, useTLS: true))
        )
        // No scheme: TLS unchanged.
        XCTAssertEqual(
            KiwiRedirect.resolveMessageRedirect("other.example:9000", from: secure, hasPassword: false),
            .follow(KiwiEndpoint(host: "other.example", port: 9000, useTLS: true))
        )
    }

    func testMessageRedirectWithoutHostRetriesCurrent() {
        XCTAssertEqual(KiwiRedirect.resolveMessageRedirect("", from: plain, hasPassword: false), .retryCurrent)
        XCTAssertEqual(KiwiRedirect.resolveMessageRedirect("http:///x", from: plain, hasPassword: false), .retryCurrent)
    }

    func testRedirectSecurityChecks() {
        // TLS → plaintext refused.
        guard case .refuse = KiwiRedirect.resolveMessageRedirect("http://kiwi.example.net:8073/", from: secure, hasPassword: false) else {
            return XCTFail("downgrade must be refused")
        }
        // Password + different host refused.
        guard case .refuse = KiwiRedirect.resolveMessageRedirect("http://other.example:8073/", from: plain, hasPassword: true) else {
            return XCTFail("password to other host must be refused")
        }
        // Password + same host, different port: allowed (busy rollover to
        // the owner's next Kiwi on another port; deviation from the desktop).
        XCTAssertEqual(
            KiwiRedirect.resolveMessageRedirect("http://kiwi.example.net:8074/", from: plain, hasPassword: true),
            .follow(KiwiEndpoint(host: "kiwi.example.net", port: 8074, useTLS: false))
        )
        // Password + same host (case, trailing dot) and port: allowed.
        guard case .follow(let same) = KiwiRedirect.resolveMessageRedirect(
            "http://KIWI.example.net.:8073/", from: plain, hasPassword: true
        ) else {
            return XCTFail("same host and port must be allowed")
        }
        XCTAssertEqual(same.normalizedHost, "kiwi.example.net")
        XCTAssertEqual(same.port, 8073)
        // Unknown scheme refused.
        guard case .refuse = KiwiRedirect.resolveMessageRedirect("ftp://other.example/", from: plain, hasPassword: false) else {
            return XCTFail("ftp must be refused")
        }
    }

    func testHTTPRedirect() throws {
        let url = try XCTUnwrap(URL(string: "http://other.example/x"))
        XCTAssertEqual(
            KiwiRedirect.resolveHTTPRedirect(url, from: plain, hasPassword: false),
            .follow(KiwiEndpoint(host: "other.example", port: 80, useTLS: false))
        )
        let tls = try XCTUnwrap(URL(string: "https://other.example/x"))
        XCTAssertEqual(
            KiwiRedirect.resolveHTTPRedirect(tls, from: plain, hasPassword: false),
            .follow(KiwiEndpoint(host: "other.example", port: 443, useTLS: true))
        )
        guard case .refuse = KiwiRedirect.resolveHTTPRedirect(url, from: secure, hasPassword: false) else {
            return XCTFail("downgrade must be refused")
        }
    }

    func testHopKey() {
        XCTAssertEqual(KiwiEndpoint(host: "Kiwi.Example.", port: 8073, useTLS: false).hopKey, "kiwi.example:8073")
        XCTAssertEqual(KiwiEndpoint(host: "k", port: 443, useTLS: true).hopKey, "https://k:443")
    }

    /// The real kiwisdr.com proxy answers port 80 with
    /// `307 Location: http://<host>:8073/<ts>/SND` (spec §13). With a password
    /// set this must be followed: same host, port change only.
    func testProxyPort80RedirectFollowedWithPassword() throws {
        let start = KiwiEndpoint(host: "newbraunfels.proxy.kiwisdr.com", port: 80, useTLS: false)
        let location = try XCTUnwrap(URL(string: "http://newbraunfels.proxy.kiwisdr.com:8073/1795684333/SND"))
        XCTAssertEqual(
            KiwiRedirect.resolveHTTPRedirect(location, from: start, hasPassword: true),
            .follow(KiwiEndpoint(host: "newbraunfels.proxy.kiwisdr.com", port: 8073, useTLS: false))
        )
        // A different host is still refused with a password.
        let elsewhere = try XCTUnwrap(URL(string: "http://other.proxy.kiwisdr.com:8073/1/SND"))
        guard case .refuse = KiwiRedirect.resolveHTTPRedirect(elsewhere, from: start, hasPassword: true) else {
            return XCTFail("password to another host must be refused")
        }
    }
}
