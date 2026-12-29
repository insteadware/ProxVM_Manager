import Foundation

extension AppModel {
    /// The macOS app's production setup. Tests replace individual parts.
    convenience init(
        preferencesStore: ConnectionPreferencesStore = ConnectionPreferencesStore(defaults: AppPreferences()),
        terminalOpener: (any TerminalOpening)? = nil,
        makeClient: @escaping ClientFactory = { endpoint, trustedFingerprint in
            ProxmoxAPIClient(
                endpoint: endpoint,
                transport: URLSessionTransport(
                    trustDelegate: ServerTrustDelegate(endpoint: endpoint, trustedFingerprint: trustedFingerprint)
                )
            )
        }
    ) {
        self.init(
            preferencesStore: preferencesStore,
            // Built here because default arguments are not main-actor isolated.
            terminalOpener: terminalOpener ?? TerminalHandoff(),
            sessionEndMonitor: MacSessionEndMonitor(),
            makeClient: makeClient
        )
    }
}
