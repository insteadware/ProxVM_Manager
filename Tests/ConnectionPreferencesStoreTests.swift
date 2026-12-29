import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

final class ConnectionPreferencesStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "ProxVMManagerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testPersistsOnlyApprovedConnectionMetadata() {
        let store = ConnectionPreferencesStore(defaults: defaults)
        let settings = ConnectionSettings(displayName: "Example", host: " pve.test ", port: 8006, username: " user@pve ")
        store.save(settings)

        let loaded = store.load()
        XCTAssertEqual(loaded, ConnectionSettings(displayName: "Example", host: "pve.test", port: 8006, username: "user@pve"))

        let allowedKeys: Set<String> = [
            ConnectionPreferencesStore.displayNameKey,
            ConnectionPreferencesStore.hostKey,
            ConnectionPreferencesStore.portKey,
            ConnectionPreferencesStore.usernameKey
        ]
        let connectionKeys = Set(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("connection.") })
        XCTAssertEqual(connectionKeys, allowedKeys)
        XCTAssertNil(defaults.object(forKey: "password"))
        XCTAssertNil(defaults.object(forKey: "connection.password"))
        XCTAssertNil(defaults.object(forKey: "connection.ticket"))
        XCTAssertNil(defaults.object(forKey: "connection.csrfToken"))
        XCTAssertNil(defaults.object(forKey: "connection.sshHost"))
        XCTAssertNil(defaults.object(forKey: "connection.sshUsername"))
        XCTAssertNil(defaults.object(forKey: "connection.sshPort"))
        XCTAssertNil(defaults.object(forKey: "ssh.password"))
        XCTAssertNil(defaults.object(forKey: "ssh.privateKey"))
    }

    func testApprovedCertificateIsScopedToHostAndPort() throws {
        let store = ConnectionPreferencesStore(defaults: defaults)
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        XCTAssertNil(store.trustedFingerprint(for: endpoint))

        store.saveTrustedFingerprint("AA:BB", for: endpoint)

        XCTAssertEqual(store.trustedFingerprint(for: endpoint), "AA:BB")
        XCTAssertEqual(store.trustedFingerprint(for: try ProxmoxEndpoint(host: "PVE.test.", port: 8006)), "AA:BB")
        XCTAssertNil(store.trustedFingerprint(for: try ProxmoxEndpoint(host: "pve.test", port: 8007)))
        XCTAssertNil(store.trustedFingerprint(for: try ProxmoxEndpoint(host: "pve2.test", port: 8006)))

        store.saveTrustedFingerprint("CC:DD", for: endpoint)
        XCTAssertEqual(store.trustedFingerprint(for: endpoint), "CC:DD")

        store.clear()
        XCTAssertNil(store.trustedFingerprint(for: endpoint))
    }

    func testClearRemovesEveryPersistedField() {
        let store = ConnectionPreferencesStore(defaults: defaults)
        store.save(ConnectionSettings(displayName: "Lab", host: "pve.test", port: 8006, username: "user@pve"))
        store.clear()
        XCTAssertEqual(store.load(), ConnectionSettings())
    }
}
