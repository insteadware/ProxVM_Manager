import Foundation

public struct HTTPRequest: Sendable {
    public let method: String
    public let url: URL
    public var headers: [String: String]
    public var body: Data?

    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Sendable {
    /// Far more than a large cluster needs. Anything bigger is refused, so a
    /// server cannot use up the computer's memory.
    public static let maximumBodySize = 16 * 1024 * 1024

    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

/// The platform's HTTPS client. macOS uses URLSession and Linux uses libsoup,
/// because URLSession on Linux cannot ask the app about a certificate.
///
/// Every implementation must:
/// - use HTTPS with TLS 1.2 or newer only;
/// - run the system's certificate and hostname validation first, and otherwise
///   accept only what `CertificatePolicy` accepts;
/// - refuse a certificate before any part of the request is sent, and then
///   throw `ProxmoxAPIError.certificateUntrusted`;
/// - return redirects as responses, never follow them;
/// - give up on a body over `HTTPResponse.maximumBodySize`, counted after any
///   decompression, with `ProxmoxAPIError.responseTooLarge`;
/// - keep no cookies, caches, stored credentials, or logs.
public protocol HTTPTransport: Sendable {
    /// Throws only `ProxmoxAPIError`.
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    /// Cancels everything in flight and closes every connection.
    func invalidate()
}
