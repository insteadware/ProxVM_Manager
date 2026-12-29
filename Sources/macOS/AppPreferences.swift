import Foundation

/// The app's own saved preferences, and nothing else.
///
/// `UserDefaults.standard` also answers from launch arguments and the global
/// domain. Another program could use those to start the app with a certificate
/// that looks approved, so reads go to the app's own domain only.
struct AppPreferences: ConnectionPreferencesBackend {
    private let defaults = UserDefaults.standard
    private let domain = Bundle.main.bundleIdentifier ?? ""

    func object(forKey key: String) -> Any? {
        defaults.persistentDomain(forName: domain)?[key]
    }

    func set(_ value: Any?, forKey key: String) {
        defaults.set(value, forKey: key)
    }

    func removeObjects(forKeys keys: [String]) -> Bool {
        defaults.removeObjects(forKeys: keys)
    }
}
