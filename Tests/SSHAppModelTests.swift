import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

@MainActor
final class SSHAppModelTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "ProxVMManagerSSHTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testTerminalHandoffUsesValidatedEndpointWithoutSavingSSHFields() async throws {
        let opener = FakeTerminalOpener()
        let model = makeModel(opener: opener)
        model.prepareHostSSH(host: " pve.test ")
        model.sshDraft?.username = " root "
        model.sshDraft?.port = 2222

        await model.openSSH()

        let expected = try SSHEndpoint(host: "pve.test", port: 2222, username: "root")
        XCTAssertEqual(opener.endpoints, [expected])
        XCTAssertNil(model.sshDraft)
        XCTAssertFalse(model.isOpeningTerminal)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("connection.") }.isEmpty)
    }

    func testInvalidDestinationNeverReachesTerminal() async {
        let opener = FakeTerminalOpener()
        let model = makeModel(opener: opener)
        model.prepareHostSSH(host: "pve.test;id")
        model.sshDraft?.username = "root"

        await model.openSSH()

        XCTAssertTrue(opener.endpoints.isEmpty)
        XCTAssertNotNil(model.sshDraft)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isOpeningTerminal)
    }

    func testFailedHandoffKeepsSessionOnlyDraftAvailableForCorrection() async {
        let opener = FakeTerminalOpener()
        opener.error = TerminalHandoffError.openFailed
        let model = makeModel(opener: opener)
        model.prepareHostSSH(host: "pve.test")
        model.sshDraft?.username = "root"
        let draftID = model.sshDraft?.id

        await model.openSSH()

        XCTAssertEqual(model.sshDraft?.id, draftID)
        XCTAssertEqual(model.errorMessage, TerminalHandoffError.openFailed.localizedDescription)
        XCTAssertFalse(model.isOpeningTerminal)
    }

    func testDelayedHandoffCannotCloseANewerDraft() async {
        let opener = FakeTerminalOpener()
        opener.suspendsNextOpen = true
        let model = makeModel(opener: opener)
        model.prepareHostSSH(host: "old.test")
        model.sshDraft?.username = "root"

        let opening = Task { await model.openSSH() }
        for _ in 0..<100 where opener.continuation == nil {
            await Task.yield()
        }
        XCTAssertNotNil(opener.continuation)

        model.cancelSSH()
        model.prepareHostSSH(host: "new.test")
        model.sshDraft?.username = "admin"
        let newDraftID = model.sshDraft?.id
        opener.resumeOpen()
        await opening.value

        XCTAssertEqual(model.sshDraft?.id, newDraftID)
        XCTAssertEqual(model.sshDraft?.host, "new.test")
        XCTAssertEqual(opener.endpoints.map(\.host), ["old.test"])
    }

    func testGuestReportedAddressIsOfferedButNotFilledIn() async throws {
        let model = AppModel(preferencesStore: ConnectionPreferencesStore(defaults: defaults), terminalOpener: FakeTerminalOpener(), makeClient: { endpoint, _ in
            ProxmoxAPIClient(endpoint: endpoint, transport: StubTransport(
                .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
                .success(200, #"{"data":[{"type":"qemu","vmid":100,"name":"guest","node":"pve","status":"running"}]}"#),
                .success(200, #"{"data":{"result":[{"ip-addresses":[{"ip-address":"2001:db8::10%$(id)"},{"ip-address":"192.0.2.20"}]}]}}"#)
            ))
        })
        model.settings = ConnectionSettings(host: "pve.test", port: 8006, username: "user@pve")
        model.password = "synthetic-never-a-real-password"
        await model.connect()

        model.prepareGuestSSH(for: try XCTUnwrap(model.virtualMachines.first))
        for _ in 0..<500 where model.sshDraft?.discoveryInProgress == true { try await Task.sleep(nanoseconds: 10_000_000) }

        XCTAssertEqual(model.sshDraft?.discoveredAddresses, ["192.0.2.20"])
        XCTAssertEqual(model.sshDraft?.host, "")
        await model.disconnect()
    }

    func testIPv6HandoffDoesNotClaimThatTerminalOpened() async {
        let model = makeModel(opener: FakeTerminalOpener())
        model.prepareHostSSH(host: "2001:db8::10")
        model.sshDraft?.username = "root"

        await model.openSSH()

        XCTAssertEqual(model.noticeMessage?.contains("If no window opened"), true)
    }

    func testStoppedGuestUsesManualEntryAndDisconnectClearsSSHState() async {
        let model = makeModel(opener: FakeTerminalOpener())
        let vm = VirtualMachine(id: "pve/100", vmid: 100, name: "test", node: "pve", status: "stopped")

        model.prepareGuestSSH(for: vm)
        XCTAssertEqual(model.sshDraft?.target, .guest(node: "pve", vmid: 100))
        XCTAssertEqual(model.sshDraft?.port, 22)
        XCTAssertFalse(model.sshDraft?.discoveryInProgress ?? true)
        XCTAssertNotNil(model.sshDraft?.discoveryMessage)

        model.sshDraft?.username = "root"
        await model.disconnect()
        XCTAssertNil(model.sshDraft)
        XCTAssertFalse(model.isOpeningTerminal)
        XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("connection.") }.isEmpty)
    }

    private func makeModel(opener: FakeTerminalOpener) -> AppModel {
        AppModel(
            preferencesStore: ConnectionPreferencesStore(defaults: defaults),
            terminalOpener: opener
        )
    }
}

@MainActor
private final class FakeTerminalOpener: TerminalOpening {
    private(set) var endpoints: [SSHEndpoint] = []
    var error: Error?
    var suspendsNextOpen = false
    private(set) var continuation: CheckedContinuation<Void, Error>?

    func open(_ endpoint: SSHEndpoint) async throws {
        endpoints.append(endpoint)
        if let error { throw error }
        if suspendsNextOpen {
            suspendsNextOpen = false
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
            }
        }
    }

    func resumeOpen() {
        let continuation = continuation
        self.continuation = nil
        continuation?.resume(returning: Void())
    }
}
