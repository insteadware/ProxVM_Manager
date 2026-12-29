import Foundation

@MainActor
protocol TerminalOpening {
    func open(_ endpoint: SSHEndpoint) async throws
}

enum TerminalHandoffError: LocalizedError, Equatable {
    case terminalUnavailable
    case openFailed

    var errorDescription: String? {
        switch self {
        case .terminalUnavailable:
            return "macOS Terminal could not be located."
        case .openFailed:
            return "macOS could not open the SSH session in Terminal. No SSH session was opened by this app."
        }
    }
}
