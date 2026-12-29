import Foundation

enum SSHTarget: Equatable {
    case proxmoxHost
    case guest(node: String, vmid: Int)
}

/// Session-only SSH metadata. Nothing from this draft is added to preferences.
struct SSHConnectionDraft: Identifiable, Equatable {
    let id: UUID
    let target: SSHTarget
    let title: String
    var host: String
    var username: String
    var port: Int
    var discoveredAddresses: [String]
    var discoveryInProgress: Bool
    var discoveryMessage: String?

    init(target: SSHTarget, title: String, host: String = "") {
        self.id = UUID()
        self.target = target
        self.title = title
        self.host = host
        self.username = ""
        self.port = 22
        self.discoveredAddresses = []
        self.discoveryInProgress = false
        self.discoveryMessage = nil
    }

    func validated() throws -> SSHEndpoint {
        try SSHEndpoint(host: host, port: port, username: username)
    }
}

struct SSHEndpoint: Equatable {
    let host: String
    let port: Int
    let username: String

    init(host: String, port: Int, username: String) throws {
        guard (1...65535).contains(port) else {
            throw SSHConnectionError.invalidPort
        }

        let validatedHost: ProxmoxEndpoint
        do {
            validatedHost = try ProxmoxEndpoint(host: host, port: port)
        } catch {
            throw SSHConnectionError.invalidHost
        }

        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard !trimmedUsername.isEmpty,
              !trimmedUsername.hasPrefix("-"),
              trimmedUsername.count <= 64,
              trimmedUsername.utf8.allSatisfy({ $0 < 128 }),
              trimmedUsername.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw SSHConnectionError.invalidUsername
        }

        self.host = validatedHost.host
        self.port = port
        self.username = trimmedUsername
    }

    /// URLComponents performs the necessary user/host escaping. No command
    /// string, shell interpolation, AppleScript, or temporary script is used.
    var terminalURL: URL {
        var components = URLComponents()
        components.scheme = "ssh"
        components.user = username
        components.host = ProxmoxEndpoint.urlHost(host)
        components.port = port
        components.path = ""
        guard let url = components.url else {
            preconditionFailure("Validated SSH endpoint must produce a URL")
        }
        return url
    }

    var displayAddress: String {
        "\(ProxmoxEndpoint.urlHost(host)):\(port)"
    }
}

enum SSHConnectionError: LocalizedError, Equatable {
    case invalidHost
    case invalidPort
    case invalidUsername

    var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "Enter a valid SSH host name or IP address, without a URL, path, or extra arguments."
        case .invalidPort:
            return "The SSH port must be between 1 and 65535."
        case .invalidUsername:
            return "Use an SSH username containing only letters, numbers, dots, underscores, or hyphens, and not starting with a hyphen."
        }
    }
}

/// The guest agent runs inside a VM and its responses remain untrusted input.
/// Accept only literal, non-loopback, non-link-local IP addresses, and cap the
/// result count so a malformed response cannot produce an unbounded UI list.
enum GuestAddressDiscovery {
    static func sanitized(_ rawAddresses: [String]) -> [String] {
        var ipv4: [String] = []
        var ipv6: [String] = []

        for raw in rawAddresses {
            if ipv4.count + ipv6.count >= 32 { break }
            let address = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.isEmpty, address.count <= 253 else { continue }

            if let bytes = IPLiteral.ipv4Bytes(address) {
                guard bytes[0] != 0,
                      bytes[0] != 127,
                      bytes[0] < 224,
                      !(bytes[0] == 169 && bytes[1] == 254),
                      !(bytes[0] == 255 && bytes[1] == 255 && bytes[2] == 255 && bytes[3] == 255) else {
                    continue
                }
                if !ipv4.contains(address) { ipv4.append(address) }
                continue
            }

            if let bytes = IPLiteral.ipv6Bytes(address) {
                let isUnspecified = bytes.allSatisfy { $0 == 0 }
                let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
                let isLinkLocal = bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
                let isMulticast = bytes[0] == 0xff
                // An IPv4 address in IPv6 form would avoid the IPv4 rules above.
                let isIPv4Mapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff
                guard !isUnspecified, !isLoopback, !isLinkLocal, !isMulticast, !isIPv4Mapped else { continue }
                if !ipv6.contains(address) { ipv6.append(address) }
            }

            if ipv4.count + ipv6.count == 32 { break }
        }
        return ipv4 + ipv6
    }
}
