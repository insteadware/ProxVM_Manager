import Foundation

/// HTTPS through URLSession, with `ServerTrustDelegate` deciding on trust.
final class URLSessionTransport: HTTPTransport {
    private let urlSession: URLSession
    private let trustDelegate: ServerTrustDelegate?

    init(trustDelegate: ServerTrustDelegate) {
        self.trustDelegate = trustDelegate

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        self.urlSession = URLSession(configuration: configuration, delegate: trustDelegate, delegateQueue: nil)
    }

    /// Test seam using an isolated URLProtocol-backed session. Production code
    /// uses the initializer above with strict server-trust handling.
    init(urlSession: URLSession, trustDelegate: ServerTrustDelegate? = nil) {
        self.trustDelegate = trustDelegate
        self.urlSession = urlSession
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        var data = Data()
        let response: URLResponse
        do {
            let bytes: URLSession.AsyncBytes
            (bytes, response) = try await urlSession.bytes(for: urlRequest)
            for try await byte in bytes {
                guard data.count < HTTPResponse.maximumBodySize else {
                    bytes.task.cancel()
                    throw ProxmoxAPIError.responseTooLarge
                }
                data.append(byte)
            }
        } catch let error as ProxmoxAPIError {
            throw error
        } catch {
            // URLSession reports a refused certificate as a plain cancellation,
            // so ask the delegate before interpreting the error.
            if let challenge = trustDelegate?.rejectedChallenge {
                throw ProxmoxAPIError.certificateUntrusted(challenge)
            }
            if error is CancellationError {
                throw ProxmoxAPIError.cancelled
            }
            if let urlError = error as? URLError {
                throw Self.map(urlError)
            }
            throw ProxmoxAPIError.unreachable
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ProxmoxAPIError.invalidResponse
        }
        return HTTPResponse(statusCode: httpResponse.statusCode, body: data)
    }

    func invalidate() {
        urlSession.invalidateAndCancel()
    }

    private static func map(_ error: URLError) -> ProxmoxAPIError {
        switch error.code {
        case .cancelled:
            return .cancelled
        case .userCancelledAuthentication:
            return .certificateRejected
        case .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .clientCertificateRejected,
             .clientCertificateRequired:
            return .secureConnectionFailed
        default:
            return .unreachable
        }
    }
}
