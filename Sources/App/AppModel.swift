import Foundation
import Observation

@MainActor
@Observable
public final class AppModel {
    /// Builds a client that accepts only the given fingerprint when the
    /// system does not trust the server's certificate by itself.
    public typealias ClientFactory = (_ endpoint: ProxmoxEndpoint, _ trustedFingerprint: String?) -> ProxmoxAPIClient

    public enum Phase: Equatable {
        case disconnected
        case connecting
        case connected
    }

    public var settings: ConnectionSettings
    public var password = ""
    public private(set) var phase: Phase = .disconnected
    /// Increases whenever typed input must be discarded, for a user interface
    /// that keeps the password in its own field until Connect is pressed.
    public private(set) var inputResetCount = 0
    public private(set) var activeEndpoint: ProxmoxEndpoint?
    public private(set) var virtualMachines: [VirtualMachine] = []
    public private(set) var hosts: [HostNode] = []
    public private(set) var storages: [HostStorage] = []
    var selectedVMID: String?
    public private(set) var isRefreshing = false
    public private(set) var lastRefresh: Date?
    public private(set) var runningActions: Set<String> = []
    public var actionRequest: VMActionRequest?
    public var trustChallenge: TrustChallenge?
    var sshDraft: SSHConnectionDraft?
    private(set) var isOpeningTerminal = false
    public var errorMessage: String?
    public var noticeMessage: String?

    @ObservationIgnored private let preferencesStore: ConnectionPreferencesStore
    @ObservationIgnored private let terminalOpener: (any TerminalOpening)?
    @ObservationIgnored private let makeClient: ClientFactory
    @ObservationIgnored private var sshDiscoveryTask: Task<Void, Never>?
    @ObservationIgnored private var client: ProxmoxAPIClient?
    @ObservationIgnored private var connectingClient: ProxmoxAPIClient?
    @ObservationIgnored private var connectionAttempt = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var trustContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private let sessionEndMonitor: (any SessionEndMonitoring)?

    init(
        preferencesStore: ConnectionPreferencesStore,
        terminalOpener: (any TerminalOpening)?,
        sessionEndMonitor: (any SessionEndMonitoring)?,
        makeClient: @escaping ClientFactory
    ) {
        self.preferencesStore = preferencesStore
        self.terminalOpener = terminalOpener
        self.sessionEndMonitor = sessionEndMonitor
        self.makeClient = makeClient
        self.settings = preferencesStore.load()
        sessionEndMonitor?.start { [weak self] reason in
            await self?.disconnect(notice: reason.notice)
        }
    }

    /// Setup for a platform without the SSH handoff.
    public convenience init(
        preferencesStore: ConnectionPreferencesStore,
        sessionEndMonitor: any SessionEndMonitoring,
        makeClient: @escaping ClientFactory
    ) {
        self.init(
            preferencesStore: preferencesStore,
            terminalOpener: nil,
            sessionEndMonitor: sessionEndMonitor,
            makeClient: makeClient
        )
    }

    public var isConnected: Bool { phase == .connected }

    public func connect() async {
        guard phase != .connecting else { return }

        // The SecureField binding is cleared on every attempt. The local value
        // exists only long enough to construct the one-time ticket request.
        let oneTimePassword = password
        password = ""

        let endpoint: ProxmoxEndpoint
        do {
            endpoint = try settings.validated()
            try settings.validatePassword(oneTimePassword)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        errorMessage = nil
        noticeMessage = nil
        phase = .connecting

        var newClient = makeClient(endpoint, preferencesStore.trustedFingerprint(for: endpoint))
        connectionAttempt += 1
        let attempt = connectionAttempt
        connectingClient = newClient

        do {
            do {
                try await newClient.authenticate(username: settings.normalizedUsername, password: oneTimePassword)
            } catch ProxmoxAPIError.certificateUntrusted(let challenge) {
                // The connection was refused before the password was sent. Ask
                // with nothing open, so no network timeout rushes the check.
                await newClient.disconnect()
                guard attempt == connectionAttempt, phase == .connecting else { return }

                let approved = await requestTrustApproval(for: challenge)
                guard attempt == connectionAttempt, phase == .connecting else { return }
                guard approved else { throw ProxmoxAPIError.certificateRejected }

                preferencesStore.saveTrustedFingerprint(challenge.fingerprint, for: endpoint)
                newClient = makeClient(endpoint, challenge.fingerprint)
                connectingClient = newClient
                try await newClient.authenticate(username: settings.normalizedUsername, password: oneTimePassword)
            }
            try Task.checkCancellation()
            guard attempt == connectionAttempt, phase == .connecting else {
                await newClient.disconnect()
                return
            }

            connectingClient = nil
            client = newClient
            activeEndpoint = endpoint
            phase = .connected

            var savedSettings = settings
            savedSettings.host = endpoint.host
            savedSettings.username = settings.normalizedUsername
            settings = savedSettings
            preferencesStore.save(savedSettings)

            startAutoRefresh()
            await refresh()
        } catch is CancellationError {
            await newClient.disconnect()
            if attempt == connectionAttempt {
                connectingClient = nil
                phase = .disconnected
            }
        } catch {
            await newClient.disconnect()
            if attempt == connectionAttempt {
                connectingClient = nil
                phase = .disconnected
                activeEndpoint = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    public func disconnect(notice: String? = nil) async {
        connectionAttempt += 1
        refreshTask?.cancel()
        refreshTask = nil
        sshDiscoveryTask?.cancel()
        sshDiscoveryTask = nil
        resolveTrustChallenge(approved: false)

        let pendingClient = connectingClient
        connectingClient = nil
        await pendingClient?.disconnect()

        let oldClient = client
        client = nil
        await oldClient?.disconnect()

        password = ""
        inputResetCount += 1
        phase = .disconnected
        activeEndpoint = nil
        virtualMachines = []
        hosts = []
        storages = []
        selectedVMID = nil
        lastRefresh = nil
        isRefreshing = false
        runningActions = []
        actionRequest = nil
        sshDraft = nil
        isOpeningTerminal = false
        errorMessage = nil
        noticeMessage = notice
    }

    public func refresh() async {
        guard phase == .connected,
              let client,
              !isRefreshing else {
            return
        }

        isRefreshing = true
        defer { if self.client === client { isRefreshing = false } }

        do {
            let inventory = try await client.listResources()
            // The session may have ended while waiting. Its data must not
            // come back, least of all into a session with another server.
            guard self.client === client else { return }
            let result = inventory.virtualMachines
            virtualMachines = result
            hosts = inventory.hosts
            storages = inventory.storages
            if lastRefresh == nil {
                // Only the first list of a session selects a VM by itself.
                selectedVMID = result.first?.id
            } else if !result.contains(where: { $0.id == selectedVMID }) {
                // The action buttons work on the selected VM, so never replace
                // one that is gone, or an empty selection, with another VM.
                selectedVMID = nil
            }
            lastRefresh = Date()
        } catch {
            await handle(error, from: client)
        }
    }

    public func request(_ action: VMAction, for vm: VirtualMachine) {
        guard action.isAvailable(vm), !runningActions.contains(vm.id) else { return }
        actionRequest = VMActionRequest(vm: vm, action: action)
    }

    public func confirmRequestedAction() {
        guard let request = actionRequest else { return }
        actionRequest = nil
        Task { await perform(request) }
    }

    public func resolveTrustChallenge(approved: Bool) {
        trustChallenge = nil
        let continuation = trustContinuation
        trustContinuation = nil
        continuation?.resume(returning: approved)
    }

    func prepareHostSSH(host: String? = nil) {
        sshDiscoveryTask?.cancel()
        sshDiscoveryTask = nil
        isOpeningTerminal = false
        let host = host ?? activeEndpoint?.host ?? settings.host
        sshDraft = SSHConnectionDraft(target: .proxmoxHost, title: "Proxmox Host", host: host)
    }

    func prepareGuestSSH(for vm: VirtualMachine) {
        sshDiscoveryTask?.cancel()
        sshDiscoveryTask = nil
        isOpeningTerminal = false

        var draft = SSHConnectionDraft(
            target: .guest(node: vm.node, vmid: vm.vmid),
            title: vm.name
        )
        draft.discoveryInProgress = vm.isRunning && client != nil
        if !draft.discoveryInProgress {
            draft.discoveryMessage = "Enter the guest's SSH address manually."
        }
        sshDraft = draft

        guard vm.isRunning, let client else { return }
        let draftID = draft.id
        sshDiscoveryTask = Task { [weak self] in
            await self?.discoverGuestAddresses(for: vm, client: client, draftID: draftID)
        }
    }

    func cancelSSH(draftID: UUID? = nil) {
        // A disappearing sheet may already have cleared its binding. Never
        // cancel a different draft that was opened in the meantime.
        if let draftID, let currentDraft = sshDraft, currentDraft.id != draftID {
            return
        }
        sshDiscoveryTask?.cancel()
        sshDiscoveryTask = nil
        sshDraft = nil
        isOpeningTerminal = false
    }

    func openSSH() async {
        guard let draft = sshDraft, !isOpeningTerminal else { return }

        let endpoint: SSHEndpoint
        do {
            endpoint = try draft.validated()
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let draftID = draft.id
        sshDiscoveryTask?.cancel()
        sshDiscoveryTask = nil
        sshDraft?.discoveryInProgress = false
        isOpeningTerminal = true

        do {
            guard let terminalOpener else { throw TerminalHandoffError.terminalUnavailable }
            try await terminalOpener.open(endpoint)
            guard sshDraft?.id == draftID else { return }
            isOpeningTerminal = false
            sshDraft = nil
            if endpoint.host.contains(":") {
                noticeMessage = "The SSH address was sent to Terminal, but some macOS versions ignore IPv6 addresses. If no window opened, use a host name or an IPv4 address."
            } else if isConnected {
                noticeMessage = "Terminal opened an SSH session to \(endpoint.displayAddress). Terminal owns authentication and host-key verification."
            }
        } catch {
            guard sshDraft?.id == draftID else { return }
            isOpeningTerminal = false
            errorMessage = error.localizedDescription
        }
    }

    private func discoverGuestAddresses(
        for vm: VirtualMachine,
        client: ProxmoxAPIClient,
        draftID: UUID
    ) async {
        do {
            let rawAddresses = try await client.guestNetworkAddresses(for: vm)
            try Task.checkCancellation()
            let addresses = GuestAddressDiscovery.sanitized(rawAddresses)

            guard var draft = sshDraft, draft.id == draftID else { return }
            draft.discoveryInProgress = false
            draft.discoveredAddresses = addresses
            if addresses.isEmpty {
                draft.discoveryMessage = "No usable guest-agent address was found. Enter the SSH host or IP manually."
            } else {
                // Never filled in automatically: the guest chooses what it
                // reports, and could name another machine.
                draft.discoveryMessage = nil
            }
            sshDraft = draft
            sshDiscoveryTask = nil
        } catch is CancellationError {
            // The sheet closed, another target opened, or the session ended.
        } catch let error as ProxmoxAPIError {
            if error == .cancelled {
                return
            }
            if error.endsSession {
                await handle(error, from: client)
                return
            }
            updateDiscoveryAfterFailure(draftID: draftID)
        } catch {
            updateDiscoveryAfterFailure(draftID: draftID)
        }
    }

    private func updateDiscoveryAfterFailure(draftID: UUID) {
        guard var draft = sshDraft, draft.id == draftID else { return }
        draft.discoveryInProgress = false
        draft.discoveryMessage = "Guest-agent discovery is unavailable. Enter the SSH host or IP manually."
        sshDraft = draft
        sshDiscoveryTask = nil
    }

    public func forgetSavedMetadata() {
        let isRemoved = preferencesStore.clear()
        if phase == .disconnected {
            settings = ConnectionSettings()
            password = ""
            inputResetCount += 1
        }
        guard isRemoved else {
            errorMessage = "The saved connection and approved certificates could not be removed. They are still saved and will be used again after a restart."
            return
        }
        noticeMessage = "Saved connection metadata and approved certificates were removed. The active session, if any, was not changed."
    }

    private func perform(_ request: VMActionRequest) async {
        guard phase == .connected,
              let client,
              request.action.isAvailable(request.vm),
              !runningActions.contains(request.vm.id) else {
            return
        }

        runningActions.insert(request.vm.id)
        defer { if self.client === client { runningActions.remove(request.vm.id) } }
        errorMessage = nil
        noticeMessage = nil

        do {
            let outcome = try await client.perform(request.action, on: request.vm)
            guard self.client === client else { return }
            switch outcome {
            case .succeeded:
                noticeMessage = "\(request.action.title) completed successfully for \(request.vm.name)."
            case .failed:
                throw ProxmoxAPIError.taskFailed
            }
            await refresh()
        } catch is CancellationError {
            // Disconnect or application teardown cancelled task observation.
        } catch {
            await handle(error, from: client)
        }
    }

    private func handle(_ error: Error, from source: ProxmoxAPIClient) async {
        // A late failure from an earlier connection must not end the current one.
        guard source === client else { return }
        if let apiError = error as? ProxmoxAPIError, apiError.endsSession {
            await disconnect()
            errorMessage = apiError.localizedDescription
            return
        }
        if let apiError = error as? ProxmoxAPIError, apiError == .cancelled {
            return
        }
        errorMessage = error.localizedDescription
    }

    private func requestTrustApproval(for challenge: TrustChallenge) async -> Bool {
        if trustContinuation != nil {
            return false
        }
        trustChallenge = challenge
        return await withCheckedContinuation { continuation in
            trustContinuation = continuation
        }
    }

    private func startAutoRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { break }
                await self?.refresh()
            }
        }
    }
}
