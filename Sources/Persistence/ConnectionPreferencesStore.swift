import Foundation

/// Where the platform keeps the app's preferences: UserDefaults on macOS, a
/// private file in the user's config folder on Linux.
public protocol ConnectionPreferencesBackend {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    /// Returns false when the values are still saved.
    func removeObjects(forKeys keys: [String]) -> Bool
}

extension UserDefaults: ConnectionPreferencesBackend {
    public func removeObjects(forKeys keys: [String]) -> Bool {
        for key in keys { removeObject(forKey: key) }
        return true
    }
}

/// Persists only non-secret connection metadata and approved certificate
/// fingerprints. No password, ticket, CSRF token, or API token is saved.
public struct ConnectionPreferencesStore {
    static let displayNameKey = "connection.displayName"
    static let hostKey = "connection.host"
    static let portKey = "connection.port"
    static let usernameKey = "connection.username"
    static let trustedCertificatesKey = "connection.trustedCertificates"

    private let defaults: any ConnectionPreferencesBackend

    public init(defaults: any ConnectionPreferencesBackend) {
        self.defaults = defaults
    }

    func load() -> ConnectionSettings {
        var settings = ConnectionSettings()
        settings.displayName = defaults.object(forKey: Self.displayNameKey) as? String ?? ""
        settings.host = defaults.object(forKey: Self.hostKey) as? String ?? ""
        settings.username = defaults.object(forKey: Self.usernameKey) as? String ?? ""
        if let port = defaults.object(forKey: Self.portKey) as? Int {
            settings.port = port
        }
        return settings
    }

    func save(_ settings: ConnectionSettings) {
        defaults.set(settings.displayName, forKey: Self.displayNameKey)
        defaults.set(settings.host.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.hostKey)
        defaults.set(settings.port, forKey: Self.portKey)
        defaults.set(settings.normalizedUsername, forKey: Self.usernameKey)
    }

    /// The SHA-256 fingerprint the user approved for this endpoint, if any.
    /// A fingerprint is public information, not a credential.
    func trustedFingerprint(for endpoint: ProxmoxEndpoint) -> String? {
        trustedCertificates[endpoint.trustKey] as? String
    }

    func saveTrustedFingerprint(_ fingerprint: String, for endpoint: ProxmoxEndpoint) {
        var certificates = trustedCertificates
        certificates[endpoint.trustKey] = fingerprint
        defaults.set(certificates, forKey: Self.trustedCertificatesKey)
    }

    private var trustedCertificates: [String: Any] {
        defaults.object(forKey: Self.trustedCertificatesKey) as? [String: Any] ?? [:]
    }

    /// Returns false when something is still saved.
    @discardableResult
    func clear() -> Bool {
        defaults.removeObjects(forKeys: [
            Self.trustedCertificatesKey, Self.displayNameKey, Self.hostKey, Self.portKey, Self.usernameKey
        ])
    }
}
