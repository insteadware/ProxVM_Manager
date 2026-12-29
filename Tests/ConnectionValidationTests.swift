import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

final class ConnectionValidationTests: XCTestCase {
    func testAcceptedHosts() throws {
        XCTAssertEqual(try ProxmoxEndpoint(host: "192.0.2.10", port: 8006).host, "192.0.2.10")
        XCTAssertEqual(try ProxmoxEndpoint(host: "pve.test", port: 8006).host, "pve.test")
        XCTAssertEqual(try ProxmoxEndpoint(host: "[fd00::10]", port: 8006).host, "fd00::10")
        XCTAssertEqual(try ProxmoxEndpoint(host: "pve.example.com.", port: 443).baseURL.absoluteString, "https://pve.example.com.:443/api2/json")
    }

    func testIPv6HostsProduceBracketedURLs() throws {
        for input in ["2001:db8::10", "[2001:db8::10]"] {
            let endpoint = try ProxmoxEndpoint(host: input, port: 8006)
            XCTAssertEqual(endpoint.host, "2001:db8::10")
            XCTAssertEqual(endpoint.baseURL.absoluteString, "https://[2001:db8::10]:8006/api2/json")
            XCTAssertEqual(endpoint.networkLabel, "[2001:db8::10]:8006")
        }
        XCTAssertEqual(
            try ProxmoxEndpoint(host: "::ffff:192.0.2.1", port: 443).baseURL.absoluteString,
            "https://[::ffff:192.0.2.1]:443/api2/json"
        )
    }

    func testRejectsURLAndInjectionLikeHostInput() {
        let invalid = [
            "https://pve.test",
            "pve.test/api2",
            "user@pve.test",
            "pve.test?x=1",
            "pve.test#fragment",
            "999.999.1.1",
            "-pve.test",
            "bad_host.test",
            "pve local"
        ]
        for host in invalid {
            XCTAssertThrowsError(try ProxmoxEndpoint(host: host, port: 8006), "Accepted invalid host: \(host)")
        }
    }

    func testValidatesUsernameRealmAndRejectsTokenSuffix() throws {
        var settings = ConnectionSettings(host: "pve.test", username: "administrator@pve")
        XCTAssertNoThrow(try settings.validated())
        XCTAssertEqual(settings.normalizedUsername, "administrator@pve")

        settings.username = "administrator"
        XCTAssertThrowsError(try settings.validated())
        settings.username = "administrator@pve!automation"
        XCTAssertThrowsError(try settings.validated())
        settings.username = "administrator @pve"
        XCTAssertThrowsError(try settings.validated())
    }

    func testPasswordValidationDoesNotAddItToSettings() throws {
        let settings = ConnectionSettings(host: "pve.test", username: "user@pve")
        XCTAssertThrowsError(try settings.validatePassword(""))
        XCTAssertNoThrow(try settings.validatePassword("synthetic-test-only"))
        XCTAssertThrowsError(try settings.validatePassword(String(repeating: "x", count: 5000)))
    }
}
