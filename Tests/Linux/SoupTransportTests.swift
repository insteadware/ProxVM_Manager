import CLinuxDesktop
import Foundation
import XCTest
@testable import LinuxPlatform
@testable import ProxmoxCore

/// The real HTTPS client against a real local server.
final class SoupTransportTests: XCTestCase {
    private static let password = "synthetic-password-never-real"
    private var server: TestHTTPSServer!

    override func setUpWithError() throws {
        server = try TestHTTPSServer()
    }

    override func tearDown() {
        server.stop()
        server = nil
    }

    func testUnknownCertificateIsRefusedBeforeAnythingIsSent() async throws {
        for host in ["localhost", "127.0.0.1", "::1"] {
            try server.use("first")
            let challenge = try await refusedChallenge(host: host, approved: nil)
            XCTAssertEqual(challenge.fingerprint, try server.fingerprint("first"))
            XCTAssertFalse(challenge.isCertificateChange)
            XCTAssertEqual(challenge.issues, ["It is not issued by an authority this computer trusts."])
            try await assertNothingWasReceived()
        }
    }

    func testApprovedCertificateIsAcceptedAndRequestArrivesUnchanged() async throws {
        for host in ["localhost", "127.0.0.1", "::1"] {
            try server.use("first")
            let endpoint = try ProxmoxEndpoint(host: host, port: server.port)
            let transport = SoupTransport(endpoint: endpoint, trustedFingerprint: try server.fingerprint("first"))
            let response = try await transport.send(HTTPRequest(
                method: "POST",
                url: try XCTUnwrap(URL(string: endpoint.baseURL.absoluteString + "/nodes/pve/tasks/UPID%3Apve%3A1/status?type=vm")),
                headers: ["Cookie": "PVEAuthCookie=PVE:synthetic", "Content-Type": "application/x-www-form-urlencoded; charset=utf-8"],
                body: Data("a=b%26c".utf8)
            ))

            XCTAssertEqual(response.statusCode, 200)
            XCTAssertTrue(String(decoding: response.body, as: UTF8.self).contains("exitstatus"))
            let request = try XCTUnwrap(server.received().first)
            XCTAssertTrue(request.hasPrefix("POST /api2/json/nodes/pve/tasks/UPID%3Apve%3A1/status?type=vm HTTP/1.1\r\n"), request)
            XCTAssertTrue(request.contains("Cookie: PVEAuthCookie=PVE:synthetic\r\n"), request)
            XCTAssertTrue(request.contains("Content-Type: application/x-www-form-urlencoded; charset=utf-8\r\n"), request)
            XCTAssertTrue(request.contains("Host: \(endpoint.networkLabel)\r\n"), request)
            XCTAssertTrue(request.hasSuffix("\r\n\r\na=b%26c"), request)
            transport.invalidate()
        }
    }

    func testChangedCertificateIsRefusedWithBothFingerprints() async throws {
        try server.use("second")
        let approved = try server.fingerprint("first")
        let challenge = try await refusedChallenge(host: "localhost", approved: approved)
        XCTAssertTrue(challenge.isCertificateChange)
        XCTAssertEqual(challenge.previousFingerprint, approved)
        XCTAssertEqual(challenge.fingerprint, try server.fingerprint("second"))
        try await assertNothingWasReceived()
    }

    func testCertificateForAnotherHostNameIsRefused() async throws {
        try server.use("othername")
        let challenge = try await refusedChallenge(host: "localhost", approved: nil)
        XCTAssertTrue(challenge.issues.contains("It is issued for a different host name."), "\(challenge.issues)")
        try await assertNothingWasReceived()
    }

    func testRedirectIsNotFollowed() async throws {
        let endpoint = try ProxmoxEndpoint(host: "localhost", port: server.port)
        // libsoup treats these differently: by default it follows this
        // redirect for GET but not for POST.
        for method in ["GET", "POST"] {
            try server.use("first redirect")
            let transport = SoupTransport(endpoint: endpoint, trustedFingerprint: try server.fingerprint("first"))
            let response = try await transport.send(HTTPRequest(method: method, url: endpoint.baseURL, headers: ["Cookie": "PVEAuthCookie=PVE:synthetic"]))
            XCTAssertEqual(response.statusCode, 307, method)
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertEqual(server.log().map(\.server), ["main"], method)
            transport.invalidate()
        }

        try server.use("first redirect")
        let client = try makeClient(approved: try server.fingerprint("first"))
        do {
            try await client.authenticate(username: "user@pve", password: Self.password)
            XCTFail("A redirect was accepted as a login")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .serverError(307))
        }
        await client.disconnect()
    }

    /// GLib would otherwise resume the first TLS session and skip the check.
    func testForgottenApprovalIsNotHonouredByResumingATLSSession() async throws {
        try server.use("first")
        let approved = try server.fingerprint("first")
        for _ in 0..<3 {
            let client = try makeClient(approved: approved)
            try await client.authenticate(username: "user@pve", password: Self.password)
            await client.disconnect()
        }
        try await server.waitForConnections(3)
        XCTAssertEqual(server.log().map(\.resumed), [false, false, false])

        try server.use("first")
        _ = try await refusedChallenge(host: "localhost", approved: nil)
        try await assertNothingWasReceived()
    }

    func testTLSVersionBelowTheMinimumIsRefusedBeforeAnythingIsSent() async throws {
        try server.use("first tls12")
        let policy = CertificatePolicy(endpoint: try ProxmoxEndpoint(host: "localhost", port: server.port), trustedFingerprint: try server.fingerprint("first"))
        let strict = ProxmoxAPIClient(endpoint: policy.endpoint, transport: SoupTransport(policy: policy, minimumTLSVersion: G_TLS_PROTOCOL_VERSION_TLS_1_3))
        do {
            try await strict.authenticate(username: "user@pve", password: Self.password)
            XCTFail("A connection below the minimum TLS version was used")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .secureConnectionFailed)
        }
        await strict.disconnect()
        try await server.waitForConnections(1)
        XCTAssertEqual(server.received(), [])

        // The production minimum accepts the same TLS 1.2 server.
        let client = try makeClient(approved: try server.fingerprint("first"))
        try await client.authenticate(username: "user@pve", password: Self.password)
        await client.disconnect()
    }

    func testServerCookiesAreNotKept() async throws {
        try server.use("first")
        let endpoint = try ProxmoxEndpoint(host: "localhost", port: server.port)
        let transport = SoupTransport(endpoint: endpoint, trustedFingerprint: try server.fingerprint("first"))
        for _ in 0..<2 { _ = try await transport.send(HTTPRequest(method: "GET", url: endpoint.baseURL)) }
        XCTAssertEqual(server.received().count, 2)
        XCTAssertFalse(server.received().contains { $0.lowercased().contains("\r\ncookie:") })
        transport.invalidate()
    }

    func testPlainHTTPIsRefused() async throws {
        let transport = SoupTransport(endpoint: try ProxmoxEndpoint(host: "localhost", port: server.port), trustedFingerprint: nil)
        do {
            _ = try await transport.send(HTTPRequest(method: "GET", url: try XCTUnwrap(URL(string: "http://localhost:\(server.port)/"))))
            XCTFail("Plain HTTP was accepted")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .invalidResponse)
        }
        XCTAssertTrue(server.log().isEmpty)
    }

    func testDisconnectAndTaskCancellationStopARequestInFlight() async throws {
        let endpoint = try ProxmoxEndpoint(host: "localhost", port: server.port)
        for cancelsTask in [false, true] {
            try server.use("first hang")
            let transport = SoupTransport(endpoint: endpoint, trustedFingerprint: try server.fingerprint("first"))
            let request = Task { try await transport.send(HTTPRequest(method: "GET", url: endpoint.baseURL)) }
            try await server.waitForConnections(1)
            let start = Date()
            if cancelsTask { request.cancel() } else { transport.invalidate() }
            do {
                _ = try await request.value
                XCTFail("The request finished although it was cancelled")
            } catch {
                XCTAssertEqual(error as? ProxmoxAPIError, .cancelled)
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 2)
            transport.invalidate()
            do {
                _ = try await transport.send(HTTPRequest(method: "GET", url: endpoint.baseURL))
                XCTFail("An invalidated transport was used")
            } catch {
                XCTAssertEqual(error as? ProxmoxAPIError, .cancelled)
            }
        }
    }

    func testOversizedResponseIsDiscarded() async throws {
        let endpoint = try ProxmoxEndpoint(host: "localhost", port: server.port)
        let transport = SoupTransport(endpoint: endpoint, trustedFingerprint: try server.fingerprint("first"))
        try server.use("first huge")
        do {
            _ = try await transport.send(HTTPRequest(method: "GET", url: endpoint.baseURL))
            XCTFail("An oversized response was accepted")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .responseTooLarge)
        }
        // A small compressed answer is not unpacked into a huge one.
        try server.use("first gzip")
        let response = try await transport.send(HTTPRequest(method: "GET", url: endpoint.baseURL))
        XCTAssertLessThan(response.body.count, 1 << 20)
        transport.invalidate()
    }

    func testEndlessInterimAnswersAreCutOff() async throws {
        let endpoint = try ProxmoxEndpoint(host: "localhost", port: server.port)
        let transport = SoupTransport(endpoint: endpoint, trustedFingerprint: try server.fingerprint("first"))
        try server.use("first interim")
        let start = Date()
        do {
            _ = try await transport.send(HTTPRequest(method: "GET", url: endpoint.baseURL))
            XCTFail("An endless answer finished")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .unreachable)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        transport.invalidate()
    }

    func testUnreachableServer() async throws {
        let endpoint = try ProxmoxEndpoint(host: "localhost", port: 1)
        let client = ProxmoxAPIClient(endpoint: endpoint, transport: SoupTransport(endpoint: endpoint, trustedFingerprint: nil))
        do {
            try await client.authenticate(username: "user@pve", password: Self.password)
            XCTFail("Connected to a closed port")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .unreachable)
        }
        await client.disconnect()
    }

    /// Everything together: prompt, approval, inventory, certificate change,
    /// and what ends up on disk.
    @MainActor
    func testWholeConnectionWithAppModelAndSettingsFile() async throws {
        try server.use("first")
        let directory = server.directory.appendingPathComponent("config")
        let model = AppModel(
            preferencesStore: ConnectionPreferencesStore(defaults: PrivateFilePreferences(directory: directory)),
            sessionEndMonitor: LinuxSessionEndMonitor(systemBus: nil, sessionBus: nil),
            makeClient: { ProxmoxAPIClient(endpoint: $0, transport: SoupTransport(endpoint: $0, trustedFingerprint: $1)) }
        )
        model.settings = ConnectionSettings(host: "localhost", port: server.port, username: "user@pve")

        model.password = Self.password
        var connecting = Task { await model.connect() }
        try await waitForPrompt(model)
        try await assertNothingWasReceived()
        model.resolveTrustChallenge(approved: true)
        await connecting.value
        XCTAssertEqual(model.phase, .connected, model.errorMessage ?? "")
        XCTAssertEqual(model.virtualMachines.map(\.vmid), [100, 101])
        XCTAssertEqual(model.hosts.map(\.name), ["pve", "pve-offline", "pve-private"])
        XCTAssertEqual(model.hosts.first?.cpu?.percentText, "42%")
        XCTAssertEqual(model.storages.map(\.name), ["backup-nas", "local", "local-lvm", "old-usb"])

        try server.use("second")
        await model.refresh()
        XCTAssertEqual(model.phase, .disconnected)
        XCTAssertNotNil(model.errorMessage)
        try await assertNothingWasReceived()

        model.password = Self.password
        connecting = Task { await model.connect() }
        try await waitForPrompt(model)
        XCTAssertEqual(model.trustChallenge?.previousFingerprint, try server.fingerprint("first"))
        XCTAssertEqual(model.trustChallenge?.fingerprint, try server.fingerprint("second"))
        model.resolveTrustChallenge(approved: false)
        await connecting.value
        try await assertNothingWasReceived()

        let saved = try String(contentsOf: directory.appendingPathComponent("settings.json"), encoding: .utf8)
        XCTAssertTrue(saved.contains(try server.fingerprint("first")))
        for secret in [Self.password, "synthetic-ticket", "synthetic-csrf", "database"] {
            XCTAssertFalse(saved.contains(secret))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["settings.json"])
    }

    /// Every VM action over the real HTTPS client, and a refused one.
    @MainActor
    func testVMActionsReachTheServer() async throws {
        let endpoint = try ProxmoxEndpoint(host: "localhost", port: server.port)
        let preferences = ConnectionPreferencesStore(defaults: PrivateFilePreferences(directory: server.directory.appendingPathComponent("config")))
        preferences.saveTrustedFingerprint(try server.fingerprint("first"), for: endpoint)
        let model = AppModel(
            preferencesStore: preferences,
            sessionEndMonitor: LinuxSessionEndMonitor(systemBus: nil, sessionBus: nil),
            makeClient: { ProxmoxAPIClient(endpoint: $0, transport: SoupTransport(endpoint: $0, trustedFingerprint: $1)) }
        )
        model.settings = ConnectionSettings(host: "localhost", port: server.port, username: "user@pve")
        model.password = Self.password
        await model.connect()
        XCTAssertEqual(model.phase, .connected, model.errorMessage ?? "")

        for (vmid, action, expected) in [(101, VMAction.start, "running"), (101, .reboot, "running"), (101, .shutdown, "stopped"), (100, .stop, "stopped")] {
            try server.use("first")
            model.request(action, for: try XCTUnwrap(model.virtualMachines.first { $0.vmid == vmid }))
            XCTAssertTrue(server.received().isEmpty, "Sent before it was confirmed")
            model.confirmRequestedAction()
            for _ in 0..<500 where model.noticeMessage == nil && model.errorMessage == nil { try await Task.sleep(nanoseconds: 10_000_000) }
            for _ in 0..<500 where !model.runningActions.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }

            XCTAssertNil(model.errorMessage)
            XCTAssertEqual(model.virtualMachines.first { $0.vmid == vmid }?.status, expected)
            let request = try XCTUnwrap(server.received().first)
            XCTAssertTrue(request.hasPrefix("POST /api2/json/nodes/pve/qemu/\(vmid)/status/\(action.rawValue) HTTP/1.1\r\n"), request)
            XCTAssertTrue(request.contains("CSRFPreventionToken: synthetic-csrf\r\n"), request)
            model.noticeMessage = nil
        }

        try server.use("first denied")
        model.request(.start, for: try XCTUnwrap(model.virtualMachines.first { $0.vmid == 100 }))
        model.confirmRequestedAction()
        for _ in 0..<500 where model.errorMessage == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(model.errorMessage, ProxmoxAPIError.permissionDenied.localizedDescription)
        XCTAssertEqual(model.phase, .connected)
        await model.disconnect()
    }

    /// Needs a certificate authority installed in the system's trust store, so
    /// it runs only when PVM_TEST_TRUSTED names a folder with trusted.crt/.key
    /// (for localhost) and trustedother.crt/.key (for other.test).
    func testSystemTrustedCertificateNeedsNoApprovalButStillMustMatchTheHost() async throws {
        guard let folder = ProcessInfo.processInfo.environment["PVM_TEST_TRUSTED"] else {
            throw XCTSkip("PVM_TEST_TRUSTED is not set")
        }
        for name in ["trusted.crt", "trusted.key", "trustedother.crt", "trustedother.key"] {
            try FileManager.default.copyItem(atPath: "\(folder)/\(name)", toPath: server.directory.appendingPathComponent(name).path)
        }
        try server.use("trusted")
        let client = try makeClient(approved: nil)
        try await client.authenticate(username: "user@pve", password: Self.password)
        await client.disconnect()

        try server.use("trustedother")
        let challenge = try await refusedChallenge(host: "localhost", approved: nil)
        XCTAssertEqual(challenge.issues, ["It is issued for a different host name."])
        try await assertNothingWasReceived()
    }

    // MARK: Helpers

    private func makeClient(host: String = "localhost", approved: String?) throws -> ProxmoxAPIClient {
        let endpoint = try ProxmoxEndpoint(host: host, port: server.port)
        return ProxmoxAPIClient(endpoint: endpoint, transport: SoupTransport(endpoint: endpoint, trustedFingerprint: approved))
    }

    private func refusedChallenge(host: String, approved: String?) async throws -> TrustChallenge {
        let client = try makeClient(host: host, approved: approved)
        do {
            try await client.authenticate(username: "user@pve", password: Self.password)
        } catch ProxmoxAPIError.certificateUntrusted(let challenge) {
            await client.disconnect()
            return challenge
        }
        XCTFail("The certificate was accepted")
        throw ProxmoxAPIError.invalidResponse
    }

    private func assertNothingWasReceived(file: StaticString = #filePath, line: UInt = #line) async throws {
        try await server.waitForConnections(1)
        XCTAssertEqual(server.received(), [], file: file, line: line)
    }

    @MainActor
    private func waitForPrompt(_ model: AppModel) async throws {
        for _ in 0..<500 where model.trustChallenge == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(model.trustChallenge, model.errorMessage ?? "")
    }
}
