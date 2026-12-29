import CryptoKit
import Foundation
import Security

enum ServerTrustAssessment {
    case systemTrusted
    case approvalRequired(TrustChallenge)
    case certificateUnavailable
}

/// Applies normal macOS TLS validation first. If that fails, `CertificatePolicy`
/// accepts only the exact leaf certificate the user approved earlier for this
/// endpoint. Anything else is refused immediately. No request, and so no
/// password, is sent to a server whose certificate was refused.
/// Redirects are refused so credentials cannot be forwarded to another origin.
final class ServerTrustDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    private let policy: CertificatePolicy

    init(endpoint: ProxmoxEndpoint, trustedFingerprint: String?) {
        self.policy = CertificatePolicy(endpoint: endpoint, trustedFingerprint: trustedFingerprint)
    }

    /// The first certificate this session refused, if any.
    var rejectedChallenge: TrustChallenge? { policy.rejectedChallenge }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handle(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        handle(challenge, completionHandler: completionHandler)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    private func handle(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        // An approval covers the configured endpoint only. Anything else, such
        // as an HTTPS proxy, gets normal macOS validation with no exceptions.
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              !space.isProxy(),
              policy.endpoint.matches(challengeHost: space.host, port: space.port) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        if accepts(trust) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// The production trust decision. Records the certificate when refused.
    func accepts(_ trust: SecTrust) -> Bool {
        switch Self.assess(trust: trust, endpoint: policy.endpoint.networkLabel) {
        case .systemTrusted:
            return true
        case .certificateUnavailable:
            return false
        case .approvalRequired(let challenge):
            return policy.acceptsUntrusted(fingerprint: challenge.fingerprint, issues: challenge.issues)
        }
    }

    /// Kept separate from URLSession so the production trust decision can be
    /// exercised with local synthetic certificates in the test suite.
    static func assess(
        trust: SecTrust,
        endpoint: String
    ) -> ServerTrustAssessment {
        var trustError: CFError?
        if SecTrustEvaluateWithError(trust, &trustError) {
            return .systemTrusted
        }

        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let certificate = chain.first else {
            return .certificateUnavailable
        }

        return .approvalRequired(
            TrustChallenge(
                endpoint: endpoint,
                fingerprint: fingerprint(for: certificate),
                issues: validationIssues(for: trust)
            )
        )
    }

    static func fingerprint(for certificate: SecCertificate) -> String {
        let data = SecCertificateCopyData(certificate) as Data
        return SHA256.hash(data: data)
            .map { String(format: "%02X", $0) }
            .joined(separator: ":")
    }

    private static func validationIssues(for trust: SecTrust) -> [String] {
        var issues: [String] = []
        if let properties = SecTrustCopyProperties(trust) as? [Any] {
            for case let property as [String: Any] in properties {
                if let title = property[kSecPropertyTypeTitle as String] as? String,
                   !title.isEmpty,
                   !issues.contains(title) {
                    issues.append(title)
                }
                if issues.count == 4 { break }
            }
        }
        return issues.isEmpty ? ["The certificate did not pass macOS validation."] : issues
    }
}
