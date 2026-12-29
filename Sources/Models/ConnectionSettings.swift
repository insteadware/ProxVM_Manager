import Foundation

/// Non-secret connection metadata. This is the only user-supplied data eligible
/// for persistence. Passwords and session credentials do not belong in this type.
public struct ConnectionSettings: Equatable {
    public var displayName: String = ""
    public var host: String = ""
    public var port: Int = 8006
    public var username: String = ""

    public init(displayName: String = "", host: String = "", port: Int = 8006, username: String = "") {
        self.displayName = displayName
        self.host = host
        self.port = port
        self.username = username
    }

    enum ValidationError: LocalizedError, Equatable {
        case emptyHost
        case invalidPort
        case emptyUsername
        case invalidUsername
        case invalidDisplayName
        case emptyPassword
        case passwordTooLong

        var errorDescription: String? {
            switch self {
            case .emptyHost:
                return "Enter the Proxmox host name or IP address."
            case .invalidPort:
                return "The port must be between 1 and 65535."
            case .emptyUsername:
                return "Enter a Proxmox username, including its realm (for example, user@pve)."
            case .invalidUsername:
                return "Use a username in the form user@realm, without spaces or token suffixes."
            case .invalidDisplayName:
                return "The display name must be 60 characters or fewer and contain no control characters."
            case .emptyPassword:
                return "Enter the password for this one-time login."
            case .passwordTooLong:
                return "The password is unexpectedly long. Check it and try again."
            }
        }
    }

    func validated() throws -> ProxmoxEndpoint {
        if displayName.count > 60 || displayName.contains(where: { $0.isNewline || $0 == "\0" }) {
            throw ValidationError.invalidDisplayName
        }
        guard (1...65535).contains(port) else {
            throw ValidationError.invalidPort
        }

        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty else {
            throw ValidationError.emptyUsername
        }
        let parts = trimmedUsername.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              !parts[1].isEmpty,
              trimmedUsername.count <= 256,
              !trimmedUsername.contains("!"),
              !trimmedUsername.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "/" || $0 == "\\" || $0 == "\0" }) else {
            throw ValidationError.invalidUsername
        }

        return try ProxmoxEndpoint(
            host: host,
            port: port,
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    func validatePassword(_ password: String) throws {
        guard !password.isEmpty else {
            throw ValidationError.emptyPassword
        }
        guard password.utf8.count <= 4096 else {
            throw ValidationError.passwordTooLong
        }
    }

    var normalizedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
