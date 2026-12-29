import Foundation

public actor ProxmoxAPIClient {
    private struct AuthenticationSession {
        var ticket: String
        var csrfToken: String
    }

    private struct AuthenticationPayload: Decodable {
        let ticket: String?
        let csrf: String?
        let needsSecondFactor: FlexibleBool?

        enum CodingKeys: String, CodingKey {
            case ticket
            case csrf = "CSRFPreventionToken"
            case needsSecondFactor = "NeedTFA"
        }
    }

    private struct Envelope<Value: Decodable>: Decodable {
        let data: Value
    }

    private let endpoint: ProxmoxEndpoint
    private let transport: any HTTPTransport
    private var authenticationSession: AuthenticationSession?

    public init(endpoint: ProxmoxEndpoint, transport: any HTTPTransport) {
        self.endpoint = endpoint
        self.transport = transport
    }

    func authenticate(username: String, password: String) async throws {
        var request = makeRequest(path: "access/ticket", method: "POST")
        request.headers["Content-Type"] = "application/x-www-form-urlencoded; charset=utf-8"
        request.body = FormEncoder.encode([
            ("username", username),
            ("password", password)
        ])

        let data = try await perform(request, authenticationAttempt: true)
        do {
            let payload = try JSONDecoder().decode(Envelope<AuthenticationPayload>.self, from: data).data
            if payload.needsSecondFactor?.value == true {
                throw ProxmoxAPIError.twoFactorRequired
            }
            guard let ticket = payload.ticket,
                  let csrfToken = payload.csrf,
                  Self.isHeaderSafe(ticket),
                  Self.isHeaderSafe(csrfToken) else {
                throw ProxmoxAPIError.malformedResponse
            }
            authenticationSession = AuthenticationSession(ticket: ticket, csrfToken: csrfToken)
        } catch let error as ProxmoxAPIError {
            throw error
        } catch {
            throw ProxmoxAPIError.malformedResponse
        }
    }

    /// Control characters, spaces, and semicolons could change the request that
    /// carries the value, or put it into a warning in the system log. Other text
    /// is allowed, because a ticket contains the user's name.
    private static func isHeaderSafe(_ value: String) -> Bool {
        (1...8192).contains(value.utf8.count) && value.utf8.allSatisfy { $0 > 32 && $0 != 127 && $0 != 59 }
    }

    /// Virtual machines, nodes, and storage, all from one request.
    func listResources() async throws -> ResourceInventory {
        var request = makeRequest(path: "cluster/resources", method: "GET")
        try authorize(&request)
        let data = try await perform(request)

        do {
            let entries = try JSONDecoder().decode(Envelope<[ResourceEntry]>.self, from: data).data
            guard entries.count <= ResourceInventory.maximumEntries else { throw ProxmoxAPIError.responseTooLarge }
            return ResourceInventory(entries: entries)
        } catch let error as ProxmoxAPIError {
            throw error
        } catch {
            throw ProxmoxAPIError.malformedResponse
        }
    }

    func perform(_ action: VMAction, on vm: VirtualMachine) async throws -> ProxmoxTaskOutcome {
        let node = try pathSegment(vm.node)
        let path = "nodes/\(node)/qemu/\(vm.vmid)/status/\(action.endpointComponent)"
        var request = makeRequest(path: path, method: "POST")
        request.body = Data()
        try authorize(&request)
        let data = try await perform(request)

        let upid: String
        do {
            upid = try JSONDecoder().decode(Envelope<String>.self, from: data).data
        } catch {
            throw ProxmoxAPIError.malformedResponse
        }
        guard let taskID = ProxmoxTaskID(upid, expectedNode: vm.node) else {
            throw ProxmoxAPIError.malformedResponse
        }
        return try await waitForTask(taskID)
    }

    private func waitForTask(_ taskID: ProxmoxTaskID) async throws -> ProxmoxTaskOutcome {
        let node = try pathSegment(taskID.node)
        let upid = try pathSegment(taskID.rawValue)
        let path = "nodes/\(node)/tasks/\(upid)/status"
        let deadline = Date().addingTimeInterval(120)

        while Date() < deadline {
            try Task.checkCancellation()
            do {
                var request = makeRequest(path: path, method: "GET")
                try authorize(&request)
                let data = try await perform(request)
                let status: ProxmoxTaskStatus
                do {
                    status = try JSONDecoder().decode(Envelope<ProxmoxTaskStatus>.self, from: data).data
                } catch {
                    throw ProxmoxAPIError.malformedResponse
                }

                if status.isRunning {
                    // The worker is still active; poll again below.
                } else if status.succeeded {
                    return .succeeded
                } else {
                    return .failed
                }
            } catch let error as ProxmoxAPIError {
                switch error {
                case .unreachable:
                    break // A transient network gap does not prove task failure.
                case .serverError(let status) where (500...599).contains(status):
                    break // The worker may still be running on Proxmox.
                default:
                    throw error
                }
            }

            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw ProxmoxAPIError.taskOutcomeUnconfirmed
    }

    private func pathSegment(_ value: String) throws -> String {
        // UPIDs contain colons and exclamation marks. Encode each dynamic path
        // component aggressively so server-provided values cannot add segments.
        guard value != ".", value != "..",
              let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw ProxmoxAPIError.malformedResponse
        }
        return encoded
    }

    func guestNetworkAddresses(for vm: VirtualMachine) async throws -> [String] {
        let node = try pathSegment(vm.node)
        let path = "nodes/\(node)/qemu/\(vm.vmid)/agent/network-get-interfaces"
        var request = makeRequest(path: path, method: "GET")
        try authorize(&request)
        let data = try await perform(request)

        do {
            let payload = try JSONDecoder().decode(Envelope<GuestNetworkPayload>.self, from: data).data
            return payload.result?.flatMap { interface in
                interface.ipAddresses?.map(\.address) ?? []
            } ?? []
        } catch {
            throw ProxmoxAPIError.malformedResponse
        }
    }

    func disconnect() {
        authenticationSession = nil
        transport.invalidate()
    }

    private func makeRequest(path: String, method: String) -> HTTPRequest {
        // `path` already contains aggressively percent-encoded dynamic segments.
        // Constructing the URL directly prevents appendingPathComponent from
        // encoding the percent signs a second time.
        guard let url = URL(string: endpoint.baseURL.absoluteString + "/" + path) else {
            preconditionFailure("Validated endpoint and encoded path must produce a URL")
        }
        return makeRequest(url: url, method: method)
    }

    private func makeRequest(url: URL, method: String) -> HTTPRequest {
        HTTPRequest(method: method, url: url, headers: [
            "Accept": "application/json",
            "Cache-Control": "no-store",
            "Pragma": "no-cache"
        ])
    }

    private func authorize(_ request: inout HTTPRequest) throws {
        guard let session = authenticationSession else {
            throw ProxmoxAPIError.sessionExpired
        }
        request.headers["Cookie"] = "PVEAuthCookie=\(session.ticket)"
        if request.method != "GET" && request.method != "HEAD" {
            request.headers["CSRFPreventionToken"] = session.csrfToken
        }
    }

    private func perform(_ request: HTTPRequest, authenticationAttempt: Bool = false) async throws -> Data {
        let response = try await transport.send(request)

        switch response.statusCode {
        case 200...299:
            return response.body
        case 401:
            throw authenticationAttempt ? ProxmoxAPIError.authenticationFailed : .sessionExpired
        case 403:
            throw authenticationAttempt ? ProxmoxAPIError.authenticationFailed : .permissionDenied
        case 404:
            throw ProxmoxAPIError.resourceNotFound
        case 400...499:
            throw ProxmoxAPIError.requestRejected
        default:
            throw ProxmoxAPIError.serverError(response.statusCode)
        }
    }
}
