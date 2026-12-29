import Foundation

public struct TrustChallenge: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let endpoint: String
    public let fingerprint: String
    public let issues: [String]
    /// The fingerprint approved earlier for this endpoint, when the server now
    /// presents a different one. `nil` means this endpoint has no approval yet.
    public var previousFingerprint: String? = nil

    public var isCertificateChange: Bool { previousFingerprint != nil }

    public init(endpoint: String, fingerprint: String, issues: [String], previousFingerprint: String? = nil) {
        self.endpoint = endpoint
        self.fingerprint = fingerprint
        self.issues = issues
        self.previousFingerprint = previousFingerprint
    }
}

/// Decides about certificates that already failed the system's validation.
/// Only the exact leaf certificate the user approved earlier for this endpoint
/// is accepted. Anything else is refused and recorded, so the app can ask the
/// user while no connection is open and then start again.
public final class CertificatePolicy: @unchecked Sendable {
    public let endpoint: ProxmoxEndpoint
    public let trustedFingerprint: String?
    private let lock = NSLock()
    private var firstRejection: TrustChallenge?

    public init(endpoint: ProxmoxEndpoint, trustedFingerprint: String?) {
        self.endpoint = endpoint
        self.trustedFingerprint = trustedFingerprint
    }

    /// The first certificate refused under this policy, if any.
    public var rejectedChallenge: TrustChallenge? {
        lock.lock()
        defer { lock.unlock() }
        return firstRejection
    }

    /// `fingerprint` is the SHA-256 of the leaf certificate, as uppercase hex
    /// pairs separated by colons.
    public func acceptsUntrusted(fingerprint: String, issues: [String]) -> Bool {
        if fingerprint == trustedFingerprint {
            return true
        }
        lock.lock()
        defer { lock.unlock() }
        if firstRejection == nil {
            firstRejection = TrustChallenge(
                endpoint: endpoint.networkLabel,
                fingerprint: fingerprint,
                issues: issues,
                previousFingerprint: trustedFingerprint
            )
        }
        return false
    }
}
