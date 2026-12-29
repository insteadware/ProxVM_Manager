import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

final class SSHConnectionTests: XCTestCase {
    func testValidatedEndpointsProduceOnlySSHDestinationURLs() throws {
        let ipv4 = try SSHEndpoint(host: " 192.0.2.20 ", port: 22, username: " admin ")
        XCTAssertEqual(ipv4.host, "192.0.2.20")
        XCTAssertEqual(ipv4.username, "admin")
        XCTAssertEqual(ipv4.terminalURL.absoluteString, "ssh://admin@192.0.2.20:22")
        XCTAssertEqual(ipv4.displayAddress, "192.0.2.20:22")

        let hostname = try SSHEndpoint(host: "server.test", port: 2222, username: "admin.user-1_test")
        XCTAssertEqual(hostname.terminalURL.absoluteString, "ssh://admin.user-1_test@server.test:2222")

        let ipv6 = try SSHEndpoint(host: "[2001:db8::10]", port: 2222, username: "root")
        XCTAssertEqual(ipv6.host, "2001:db8::10")
        XCTAssertEqual(ipv6.terminalURL.absoluteString, "ssh://root@[2001:db8::10]:2222")
        XCTAssertEqual(ipv6.displayAddress, "[2001:db8::10]:2222")
    }

    func testRejectsHostsContainingURLsPathsOptionsOrCommands() {
        let unsafeHosts = [
            "ssh://pve.test",
            "pve.test/path",
            "pve.test?command=id",
            "pve.test#fragment",
            "root@pve.test",
            "pve.test:22",
            "pve.test -o ProxyCommand=id",
            "pve.test;id",
            "pve.test$(id)",
            "pve.test\\id",
            "pve.test\nid",
            "999.999.999.999"
        ]

        for host in unsafeHosts {
            XCTAssertThrowsError(try SSHEndpoint(host: host, port: 22, username: "root"), host) { error in
                XCTAssertEqual(error as? SSHConnectionError, .invalidHost)
            }
        }
    }

    func testRejectsUnsafeUsernamesAndInvalidPorts() {
        let unsafeUsernames = [
            "", " ", "root@pam", "root/id", "root;id", "root id",
            "root\nid", "root=id", "røøt", String(repeating: "a", count: 65)
        ]
        for username in unsafeUsernames {
            XCTAssertThrowsError(try SSHEndpoint(host: "pve.test", port: 22, username: username), username) { error in
                XCTAssertEqual(error as? SSHConnectionError, .invalidUsername)
            }
        }

        for port in [-1, 0, 65536] {
            XCTAssertThrowsError(try SSHEndpoint(host: "pve.test", port: port, username: "root")) { error in
                XCTAssertEqual(error as? SSHConnectionError, .invalidPort)
            }
        }
    }

    func testGuestDiscoveryAcceptsOnlyUsableLiteralAddresses() {
        let addresses = GuestAddressDiscovery.sanitized([
            " 192.0.2.20 ", "192.0.2.20", "198.51.100.2",
            "2001:db8::10", "2001:db8::10",
            "0.0.0.0", "127.0.0.1", "224.0.0.1", "255.255.255.255",
            "169.254.10.2", // Link-local, must be rejected. secret-guard: allow
            "::", "::1", "fe80::1", "ff02::1",
            "guest.test", "192.0.2.30/24", "ssh://192.0.2.40", "not an address"
        ])

        XCTAssertEqual(addresses, ["192.0.2.20", "198.51.100.2", "2001:db8::10"])
    }

    func testTextHiddenInAnIPv6AddressIsRejectedEverywhere() {
        let hidden = ["en0", ";id", "$(id)", "`id`", "|id", "'\"", "${IFS}x", "", "25x"].map { "2001:db8::10%" + $0 } + ["fe80::1%en0", "::1%x"]
        for address in hidden {
            XCTAssertEqual(GuestAddressDiscovery.sanitized([address]), [], address)
            XCTAssertThrowsError(try SSHEndpoint(host: address, port: 22, username: "root"), address)
            XCTAssertThrowsError(try ProxmoxEndpoint(host: address, port: 8006), address)
        }
    }

    func testDisguisedAddressesAreRejected() {
        let mapped = ["::ffff:127.0.0.1", "::ffff:7f00:1", "::ffff:192.0.2.1", "0:0:0:0:0:0:0:1"]
        XCTAssertEqual(GuestAddressDiscovery.sanitized(mapped + ["0177.0.0.1", "192.0.2.010", "192.0.2.1%x"]), [])
        XCTAssertThrowsError(try SSHEndpoint(host: "0177.0.0.1", port: 22, username: "root"))
        XCTAssertThrowsError(try SSHEndpoint(host: "pve.test", port: 22, username: "-oProxyCommand"))
        XCTAssertNoThrow(try SSHEndpoint(host: "pve.test", port: 22, username: "a-b"))
    }

    func testGuestDiscoveryCapsEveryAddressFamilyAtCombinedLimit() {
        let raw = (1...40).map { "198.51.100.\($0)" }
        let addresses = GuestAddressDiscovery.sanitized(raw)
        XCTAssertEqual(addresses.count, 32)
        XCTAssertEqual(addresses.first, "198.51.100.1")
        XCTAssertEqual(addresses.last, "198.51.100.32")
    }
}
