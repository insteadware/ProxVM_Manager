#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

/// Strict parsing of IP addresses.
///
/// The system's `inet_pton` is too lenient on its own: on macOS it accepts any
/// text after a "%" in an IPv6 address, and leading zeros in IPv4 that other
/// programs read as octal.
enum IPLiteral {
    static func ipv4Bytes(_ text: String) -> [UInt8]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts.allSatisfy({ part in
                  (1...3).contains(part.utf8.count) &&
                  part.utf8.allSatisfy { (48...57).contains($0) } &&
                  (part.utf8.count == 1 || part.utf8.first != 48)
              }) else {
            return nil
        }
        var address = in_addr()
        guard inet_pton(AF_INET, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

    static func ipv6Bytes(_ text: String) -> [UInt8]? {
        guard text.utf8.allSatisfy({ byte in
            switch byte {
            case 48...58, 65...70, 97...102, 46: return true // 0-9 : A-F a-f .
            default: return false
            }
        }) else {
            return nil
        }
        var address = in6_addr()
        guard inet_pton(AF_INET6, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }
}

public struct ProxmoxEndpoint: Equatable {
    public let host: String
    public let port: Int
    public let displayName: String

    public init(host: String, port: Int, displayName: String = "") throws {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            throw ConnectionSettings.ValidationError.emptyHost
        }
        guard (1...65535).contains(port) else {
            throw ConnectionSettings.ValidationError.invalidPort
        }

        let unwrappedHost: String
        if trimmedHost.hasPrefix("[") && trimmedHost.hasSuffix("]") {
            unwrappedHost = String(trimmedHost.dropFirst().dropLast())
        } else {
            unwrappedHost = trimmedHost
        }

        guard Self.isValidHost(unwrappedHost) else {
            throw EndpointError.invalidHost
        }

        self.host = unwrappedHost
        self.port = port
        self.displayName = displayName
    }

    var baseURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.urlHost(host)
        components.port = port
        components.path = "/api2/json"
        guard let url = components.url else {
            preconditionFailure("Validated endpoint must produce a URL")
        }
        return url
    }

    public var displayLabel: String {
        displayName.isEmpty ? host : displayName
    }

    public var networkLabel: String {
        "\(Self.urlHost(host)):\(port)"
    }

    /// A URL needs brackets around an IPv6 address. URLComponents does not add
    /// them: it returns no URL at all for a bare IPv6 host.
    static func urlHost(_ host: String) -> String {
        host.contains(":") ? "[\(host)]" : host
    }

    /// Stable identity for a remembered certificate. Different spellings of the
    /// same host must not look like a server that was never seen before.
    var trustKey: String {
        "\(Self.canonicalHost(host))|\(port)"
    }

    /// True only when a TLS challenge came from this exact host and port.
    func matches(challengeHost: String, port challengePort: Int) -> Bool {
        challengePort == port && Self.canonicalHost(challengeHost) == Self.canonicalHost(host)
    }

    private static func canonicalHost(_ host: String) -> String {
        var value = host.lowercased()
        if value.hasPrefix("[") && value.hasSuffix("]") {
            value = String(value.dropFirst().dropLast())
        }
        if let bytes = IPLiteral.ipv6Bytes(value) {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return value.hasSuffix(".") ? String(value.dropLast()) : value
    }

    enum EndpointError: LocalizedError, Equatable {
        case invalidHost

        var errorDescription: String? {
            "Enter only a valid host name or IP address, without a URL scheme, path, query, or credentials."
        }
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty,
              host.count <= 253,
              !host.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "/" || $0 == "\\" || $0 == "@" || $0 == "?" || $0 == "#" || $0 == "\0" }) else {
            return false
        }

        if IPLiteral.ipv6Bytes(host) != nil || IPLiteral.ipv4Bytes(host) != nil {
            return true
        }

        // Numeric dotted input is intended to be IPv4; do not accept malformed
        // forms that a DNS resolver might interpret differently.
        if host.allSatisfy({ $0.isNumber || $0 == "." }) {
            return false
        }

        let withoutTrailingDot = host.hasSuffix(".") ? String(host.dropLast()) : host
        let labels = withoutTrailingDot.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            guard !label.isEmpty,
                  label.count <= 63,
                  label.first != "-",
                  label.last != "-" else {
                return false
            }
            return label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
