import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

/// Stands in for the platform's HTTPS client. It applies the production
/// certificate policy to a synthetic untrusted certificate when given one.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    enum Stub {
        case success(Int, String)
    }

    static let fingerprint = "11:22:33"

    private let lock = NSLock()
    private var stubs: [Stub]
    private var requests: [HTTPRequest] = []
    private var isInvalidated = false
    private let policy: CertificatePolicy?

    convenience init(_ stubs: Stub..., policy: CertificatePolicy? = nil) {
        self.init(stubs, policy: policy)
    }

    init(_ stubs: [Stub], policy: CertificatePolicy? = nil) {
        self.stubs = stubs
        self.policy = policy
    }

    func recordedRequests() -> [HTTPRequest] {
        lock.withLock { requests }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if let policy, !policy.acceptsUntrusted(fingerprint: Self.fingerprint, issues: ["Untrusted issuer"]) {
            throw ProxmoxAPIError.certificateUntrusted(try XCTUnwrap(policy.rejectedChallenge))
        }
        return try lock.withLock {
            guard !isInvalidated else { throw ProxmoxAPIError.cancelled }
            requests.append(request)
            guard !stubs.isEmpty, case .success(let status, let body) = stubs.removeFirst() else {
                throw ProxmoxAPIError.unreachable
            }
            return HTTPResponse(statusCode: status, body: Data(body.utf8))
        }
    }

    func invalidate() {
        lock.withLock { isInvalidated = true }
    }
}

#if !os(macOS)
extension AppModel {
    /// Same shape as the macOS production initializer, without a real network.
    convenience init(
        preferencesStore: ConnectionPreferencesStore,
        terminalOpener: (any TerminalOpening)? = nil,
        makeClient: @escaping ClientFactory = { endpoint, _ in
            ProxmoxAPIClient(endpoint: endpoint, transport: StubTransport())
        }
    ) {
        self.init(
            preferencesStore: preferencesStore,
            terminalOpener: terminalOpener,
            sessionEndMonitor: nil,
            makeClient: makeClient
        )
    }
}
#endif
