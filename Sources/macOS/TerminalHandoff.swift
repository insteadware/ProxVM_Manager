import AppKit
import Foundation

@MainActor
final class TerminalHandoff: TerminalOpening {
    func open(_ endpoint: SSHEndpoint) async throws {
        guard let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw TerminalHandoffError.terminalUnavailable
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                NSWorkspace.shared.open(
                    [endpoint.terminalURL],
                    withApplicationAt: terminalURL,
                    configuration: configuration
                ) { _, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: Void())
                    }
                }
            }
        } catch {
            throw TerminalHandoffError.openFailed
        }
    }
}
