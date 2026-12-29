import Foundation
import Glibc
import XCTest
@testable import LinuxPlatform
@testable import ProxmoxCore

final class PrivateFilePreferencesTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent("settings.json") }

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pvm-tests-\(UUID().uuidString)/nested/config")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent().deletingLastPathComponent())
    }

    func testSettingsSurviveARestartAndAreReadableOnlyByTheUser() throws {
        let previousMask = umask(0)
        defer { umask(previousMask) }
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        let store = ConnectionPreferencesStore(defaults: PrivateFilePreferences(directory: directory))
        store.save(ConnectionSettings(displayName: "Lab", host: "pve.test", port: 8007, username: "user@pve"))
        store.saveTrustedFingerprint("AA:BB", for: endpoint)

        XCTAssertEqual(try permissions(directory), 0o700)
        XCTAssertEqual(try permissions(file), 0o600)

        let reopened = ConnectionPreferencesStore(defaults: PrivateFilePreferences(directory: directory))
        XCTAssertEqual(reopened.load(), ConnectionSettings(displayName: "Lab", host: "pve.test", port: 8007, username: "user@pve"))
        XCTAssertEqual(reopened.trustedFingerprint(for: endpoint), "AA:BB")

        reopened.clear()
        let cleared = ConnectionPreferencesStore(defaults: PrivateFilePreferences(directory: directory))
        XCTAssertEqual(cleared.load(), ConnectionSettings())
        XCTAssertNil(cleared.trustedFingerprint(for: endpoint))
    }

    func testLoosePermissionsAreTightened() throws {
        PrivateFilePreferences(directory: directory).set("pve.test", forKey: "connection.host")
        chmod(directory.path, 0o755)
        chmod(file.path, 0o644)

        XCTAssertEqual(PrivateFilePreferences(directory: directory).object(forKey: "connection.host") as? String, "pve.test")

        XCTAssertEqual(try permissions(directory), 0o700)
        XCTAssertEqual(try permissions(file), 0o600)
    }

    func testDamagedFileAndFailedSaveAreReported() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "not json".write(to: file, atomically: true, encoding: .utf8)
        let damaged = PrivateFilePreferences(directory: directory)
        XCTAssertNotNil(damaged.loadFailure)
        XCTAssertNil(damaged.object(forKey: "connection.host"))

        // A file where the folder should be makes saving impossible.
        let blocked = PrivateFilePreferences(directory: file.appendingPathComponent("config"))
        var message: String?
        blocked.onFailure = { message = $0 }
        blocked.set("pve.test", forKey: "connection.host")
        XCTAssertNotNil(message)
    }

    func testForgettingDeletesTheFileWhenItCannotBeRewritten() throws {
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        let store = ConnectionPreferencesStore(defaults: PrivateFilePreferences(directory: directory))
        store.saveTrustedFingerprint("AA:BB", for: endpoint)
        // Like a full disk: no new file can be written, but deleting works.
        var limit = rlimit()
        getrlimit(__rlimit_resource_t(RLIMIT_FSIZE.rawValue), &limit)
        let previousHandler = signal(SIGXFSZ, SIG_IGN)
        var none = rlimit(rlim_cur: 0, rlim_max: limit.rlim_max)
        setrlimit(__rlimit_resource_t(RLIMIT_FSIZE.rawValue), &none)
        let isRemoved = store.clear()
        setrlimit(__rlimit_resource_t(RLIMIT_FSIZE.rawValue), &limit)
        signal(SIGXFSZ, previousHandler)

        XCTAssertTrue(isRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(ConnectionPreferencesStore(defaults: PrivateFilePreferences(directory: directory)).trustedFingerprint(for: endpoint))
    }

    func testSomethingOtherThanAFileIsIgnored() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(file.path, 0o600), 0)
        XCTAssertNotNil(PrivateFilePreferences(directory: directory).loadFailure)
    }

    /// Needs files made by another user, so it runs only when PVM_TEST_FOREIGN
    /// names a folder with "folder" and "file" settings folders to refuse.
    func testSettingsOfAnotherUserAreIgnored() throws {
        guard let base = ProcessInfo.processInfo.environment["PVM_TEST_FOREIGN"] else { throw XCTSkip("PVM_TEST_FOREIGN is not set") }
        for name in ["folder", "file"] {
            let preferences = PrivateFilePreferences(directory: URL(fileURLWithPath: base).appendingPathComponent(name))
            XCTAssertNotNil(preferences.loadFailure, name)
            XCTAssertNil(preferences.object(forKey: "connection.trustedCertificates"), name)
        }
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }
}
