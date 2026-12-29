import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

@MainActor
final class AppModelTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "ProxVMManagerAppModelTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testEveryLoginAttemptImmediatelyClearsPasswordBinding() async {
        let model = AppModel(preferencesStore: ConnectionPreferencesStore(defaults: defaults))
        model.settings = ConnectionSettings(host: "pve.test", port: 0, username: "user@pve")
        model.password = "synthetic-never-a-real-password"

        await model.connect()

        XCTAssertEqual(model.password, "")
        XCTAssertEqual(model.phase, .disconnected)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("connection.") }, [])
    }

    func testDisconnectClearsTransientFieldsAndTrustPrompt() async {
        let model = AppModel(preferencesStore: ConnectionPreferencesStore(defaults: defaults))
        model.password = "synthetic"
        model.errorMessage = "synthetic error"
        model.trustChallenge = TrustChallenge(endpoint: "pve.test:8006", fingerprint: "AA:BB", issues: ["Untrusted issuer"])

        await model.disconnect()

        XCTAssertEqual(model.password, "")
        XCTAssertNil(model.trustChallenge)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.phase, .disconnected)
        XCTAssertTrue(model.virtualMachines.isEmpty)
    }

    func testForgetMetadataResetsDisconnectedConnectionForm() throws {
        let store = ConnectionPreferencesStore(defaults: defaults)
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        store.saveTrustedFingerprint("AA:BB", for: endpoint)
        store.save(ConnectionSettings(displayName: "Lab", host: "pve.test", port: 8006, username: "user@pve"))
        let model = AppModel(preferencesStore: store)
        XCTAssertEqual(model.settings.host, "pve.test")

        model.forgetSavedMetadata()

        XCTAssertEqual(model.settings, ConnectionSettings())
        XCTAssertEqual(store.load(), ConnectionSettings())
        XCTAssertNil(store.trustedFingerprint(for: endpoint))
    }

    func testEndingASessionOrForgettingDiscardsTypedInput() async {
        let model = AppModel(preferencesStore: ConnectionPreferencesStore(defaults: defaults))
        let start = model.inputResetCount
        // Also while disconnected: a password may have been typed, not sent.
        await model.disconnect(notice: "locked")
        XCTAssertEqual(model.inputResetCount, start + 1)
        model.forgetSavedMetadata()
        XCTAssertEqual(model.inputResetCount, start + 2)
    }

    func testForgetDoesNotClaimSuccessWhenNothingWasRemoved() {
        struct Stuck: ConnectionPreferencesBackend {
            func object(forKey key: String) -> Any? { nil }
            func set(_ value: Any?, forKey key: String) {}
            func removeObjects(forKeys keys: [String]) -> Bool { false }
        }
        let model = AppModel(preferencesStore: ConnectionPreferencesStore(defaults: Stuck()))
        model.forgetSavedMetadata()
        XCTAssertNil(model.noticeMessage)
        XCTAssertEqual(model.errorMessage?.contains("still saved"), true)
    }

    func testApprovingACertificateSavesItAndRetriesWithThatPin() async throws {
        let store = ConnectionPreferencesStore(defaults: defaults)
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        var pins: [String?] = []
        let model = makeModel(store: store, pins: { pins.append($0) })

        let connecting = Task { await model.connect() }
        try await waitForTrustPrompt(model)
        XCTAssertEqual(model.trustChallenge?.isCertificateChange, false)
        XCTAssertNil(store.trustedFingerprint(for: endpoint))

        model.resolveTrustChallenge(approved: true)
        await connecting.value

        XCTAssertEqual(model.phase, .connected)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(pins, [nil, StubTransport.fingerprint])
        XCTAssertEqual(store.trustedFingerprint(for: endpoint), StubTransport.fingerprint)
        await model.disconnect()
    }

    func testRejectingAChangedCertificateKeepsTheOldApproval() async throws {
        let store = ConnectionPreferencesStore(defaults: defaults)
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        store.saveTrustedFingerprint("AA:BB", for: endpoint)
        var pins: [String?] = []
        let model = makeModel(store: store, pins: { pins.append($0) })

        let connecting = Task { await model.connect() }
        try await waitForTrustPrompt(model)
        XCTAssertEqual(model.trustChallenge?.previousFingerprint, "AA:BB")
        model.resolveTrustChallenge(approved: false)
        await connecting.value

        XCTAssertEqual(model.phase, .disconnected)
        XCTAssertEqual(model.errorMessage, ProxmoxAPIError.certificateRejected.localizedDescription)
        XCTAssertEqual(pins, ["AA:BB"])
        XCTAssertEqual(store.trustedFingerprint(for: endpoint), "AA:BB")
    }

    func testDisconnectDuringTrustPromptSavesNothing() async throws {
        let store = ConnectionPreferencesStore(defaults: defaults)
        let model = makeModel(store: store, pins: { _ in })

        let connecting = Task { await model.connect() }
        try await waitForTrustPrompt(model)
        await model.disconnect()
        await connecting.value

        XCTAssertEqual(model.phase, .disconnected)
        XCTAssertNil(model.trustChallenge)
        XCTAssertNil(store.trustedFingerprint(for: try ProxmoxEndpoint(host: "pve.test", port: 8006)))
    }

    func testCertificateChangeDuringASessionEndsIt() async throws {
        let store = ConnectionPreferencesStore(defaults: defaults)
        store.saveTrustedFingerprint(StubTransport.fingerprint, for: try ProxmoxEndpoint(host: "pve.test", port: 8006))
        let transport = ChangingTransport()
        let model = AppModel(preferencesStore: store, makeClient: { endpoint, _ in
            ProxmoxAPIClient(endpoint: endpoint, transport: transport)
        })
        model.settings = ConnectionSettings(host: "pve.test", port: 8006, username: "user@pve")
        model.password = "synthetic-never-a-real-password"
        await model.connect()
        XCTAssertEqual(model.phase, .connected)

        await model.refresh()

        XCTAssertEqual(model.phase, .disconnected)
        XCTAssertNil(model.activeEndpoint)
        XCTAssertEqual(model.errorMessage, ProxmoxAPIError.certificateUntrusted(ChangingTransport.challenge).localizedDescription)
    }

    func testHostUsageAppearsWithTheInventoryAndIsClearedOnDisconnect() async {
        let model = AppModel(preferencesStore: ConnectionPreferencesStore(defaults: defaults), makeClient: { endpoint, _ in
            ProxmoxAPIClient(endpoint: endpoint, transport: StubTransport(
                .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
                .success(200, HostResourcesTests.response)
            ))
        })
        model.settings = ConnectionSettings(host: "pve.test", port: 8006, username: "user@pve")
        model.password = "synthetic-never-a-real-password"

        await model.connect()

        XCTAssertEqual(model.virtualMachines.map(\.vmid), [100])
        XCTAssertEqual(model.hosts.map(\.name), ["pve1", "pve2", "pve3"])
        XCTAssertFalse(model.storages.isEmpty)

        await model.disconnect()

        XCTAssertTrue(model.hosts.isEmpty)
        XCTAssertTrue(model.storages.isEmpty)
    }

    func testRefreshKeepsTheSelectedVM() async {
        let model = await connectedModel(inventories: [[100, 101, 102], [102, 100, 101]])
        XCTAssertEqual(model.selectedVMID, "pve/100")
        model.selectedVMID = "pve/102"

        await model.refresh()

        XCTAssertEqual(model.virtualMachines.map(\.vmid), [102, 100, 101])
        XCTAssertEqual(model.selectedVMID, "pve/102")
    }

    func testRefreshDoesNotSelectAVMAfterTheUserDeselected() async {
        let model = await connectedModel(inventories: [[100, 101], [100, 101]])
        model.selectedVMID = nil

        await model.refresh()

        XCTAssertEqual(model.virtualMachines.count, 2)
        XCTAssertNil(model.selectedVMID)
    }

    func testRefreshDoesNotReplaceARemovedVMWithAnother() async {
        let model = await connectedModel(inventories: [[100, 101], [100], [100, 101]])
        model.selectedVMID = "pve/101"

        await model.refresh()
        XCTAssertNil(model.selectedVMID)

        await model.refresh()
        XCTAssertNil(model.selectedVMID)
    }

    func testANewSessionSelectsAVMAgain() async {
        let model = await connectedModel(inventories: [[100]])
        model.selectedVMID = nil
        await model.disconnect()
        model.password = "synthetic-never-a-real-password"

        await model.connect()

        XCTAssertEqual(model.selectedVMID, "pve/100")
    }

    func testALateAnswerCannotBringAnEndedSessionBack() async throws {
        for path in ["cluster/resources", "status/stop"] {
            let transport = HeldTransport(holding: path)
            let model = AppModel(preferencesStore: ConnectionPreferencesStore(defaults: defaults), makeClient: { endpoint, _ in
                ProxmoxAPIClient(endpoint: endpoint, transport: transport)
            })
            model.settings = ConnectionSettings(host: "pve.test", port: 8006, username: "user@pve")
            model.password = "synthetic-never-a-real-password"
            await model.connect()
            let vm = try XCTUnwrap(model.virtualMachines.first)
            transport.startHolding()

            if path == "status/stop" {
                model.request(.stop, for: vm)
                model.confirmRequestedAction()
            } else {
                Task { await model.refresh() }
            }
            for _ in 0..<500 where !transport.isHolding { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertTrue(transport.isHolding)
            await model.disconnect()
            transport.release()
            try await Task.sleep(nanoseconds: 100_000_000)

            XCTAssertEqual(model.phase, .disconnected)
            XCTAssertTrue(model.virtualMachines.isEmpty)
            XCTAssertNil(model.selectedVMID)
            XCTAssertNil(model.lastRefresh)
            XCTAssertNil(model.noticeMessage)
            XCTAssertNil(model.errorMessage)
        }
    }

    /// Connects, and answers each inventory request with the next VM IDs.
    private func connectedModel(inventories: [[Int]]) async -> AppModel {
        let model = AppModel(preferencesStore: ConnectionPreferencesStore(defaults: defaults), makeClient: { endpoint, _ in
            let responses = inventories.map { ids in
                let entries = ids.map { #"{"type":"qemu","vmid":\#($0),"node":"pve","status":"running"}"# }
                return StubTransport.Stub.success(200, #"{"data":[\#(entries.joined(separator: ","))]}"#)
            }
            return ProxmoxAPIClient(endpoint: endpoint, transport: StubTransport(
                [.success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#)] + responses
            ))
        })
        model.settings = ConnectionSettings(host: "pve.test", port: 8006, username: "user@pve")
        model.password = "synthetic-never-a-real-password"
        await model.connect()
        XCTAssertEqual(model.phase, .connected)
        return model
    }

    func testSleepAndScreenLockEndTheSession() async throws {
        for reason in [SessionEndReason.sleep, .screenLock, .userSwitch] {
            let monitor = FakeSessionEndMonitor()
            let model = AppModel(
                preferencesStore: ConnectionPreferencesStore(defaults: defaults),
                sessionEndMonitor: monitor,
                makeClient: { endpoint, _ in
                    ProxmoxAPIClient(endpoint: endpoint, transport: StubTransport(
                        .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
                        .success(200, #"{"data":[]}"#)
                    ))
                }
            )
            model.settings = ConnectionSettings(host: "pve.test", port: 8006, username: "user@pve")
            model.password = "synthetic-never-a-real-password"
            await model.connect()
            XCTAssertEqual(model.phase, .connected)

            await monitor.onEnd?(reason)

            XCTAssertEqual(model.phase, .disconnected)
            XCTAssertEqual(model.noticeMessage, reason.notice)
        }
    }

    /// Uses the production certificate policy with a synthetic certificate.
    private func makeModel(
        store: ConnectionPreferencesStore,
        pins: @escaping (String?) -> Void
    ) -> AppModel {
        let model = AppModel(preferencesStore: store, makeClient: { endpoint, trustedFingerprint in
            pins(trustedFingerprint)
            return ProxmoxAPIClient(endpoint: endpoint, transport: StubTransport(
                .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
                .success(200, #"{"data":[]}"#),
                policy: CertificatePolicy(endpoint: endpoint, trustedFingerprint: trustedFingerprint)
            ))
        })
        model.settings = ConnectionSettings(host: "pve.test", port: 8006, username: "user@pve")
        model.password = "synthetic-never-a-real-password"
        return model
    }

    private func waitForTrustPrompt(_ model: AppModel) async throws {
        for _ in 0..<500 where model.trustChallenge == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNotNil(model.trustChallenge)
    }
}

@MainActor
private final class FakeSessionEndMonitor: SessionEndMonitoring {
    private(set) var onEnd: (@MainActor (SessionEndReason) async -> Void)?

    func start(onEnd: @escaping @MainActor (SessionEndReason) async -> Void) {
        self.onEnd = onEnd
    }
}

/// Logs in and lists VMs once, then presents another certificate.
private final class ChangingTransport: HTTPTransport, @unchecked Sendable {
    static let challenge = TrustChallenge(endpoint: "pve.test:8006", fingerprint: "44:55", issues: [], previousFingerprint: "11:22:33")
    private let stub = StubTransport(
        .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
        .success(200, #"{"data":[]}"#)
    )

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard stub.recordedRequests().count < 2 else { throw ProxmoxAPIError.certificateUntrusted(Self.challenge) }
        return try await stub.send(request)
    }

    func invalidate() {}
}

/// Answers normally, but can hold back one kind of request until released.
private final class HeldTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let path: String
    private var holds = false
    private var held: CheckedContinuation<Void, Never>?

    init(holding path: String) { self.path = path }

    var isHolding: Bool { lock.withLock { held != nil } }
    func startHolding() { lock.withLock { holds = true } }
    func release() { lock.withLock { held?.resume(); held = nil } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if lock.withLock({ holds }), request.url.path.hasSuffix(path) {
            await withCheckedContinuation { continuation in lock.withLock { held = continuation } }
        }
        let body = switch request.url.path {
        case let path where path.hasSuffix("access/ticket"):
            #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#
        case let path where path.hasSuffix("status/stop"):
            #"{"data":"UPID:pve:1:1:1:qmstop:100:user@pve:"}"#
        case let path where path.hasSuffix("/status"):
            #"{"data":{"status":"stopped","exitstatus":"OK"}}"#
        default:
            #"{"data":[{"type":"qemu","vmid":100,"name":"old-vm","node":"pve","status":"running"}]}"#
        }
        return HTTPResponse(statusCode: 200, body: Data(body.utf8))
    }

    func invalidate() {}
}
