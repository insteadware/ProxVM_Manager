import CLinuxDesktop
import Foundation
import ProxmoxCore

/// HTTPS through libsoup 3.
///
/// GLib's TLS code validates the certificate chain and host name against the
/// system's trusted certificates first. Only if that fails does it ask this
/// class, and only what `CertificatePolicy` accepts is allowed. The answer is
/// given during the TLS handshake, so nothing of the request, and so no
/// password, reaches a server whose certificate was refused.
public final class SoupTransport: HTTPTransport, @unchecked Sendable {
    private let policy: CertificatePolicy
    private let minimumTLSVersion: GTlsProtocolVersion
    private let worker = SoupWorker()

    public convenience init(endpoint: ProxmoxEndpoint, trustedFingerprint: String?) {
        self.init(
            policy: CertificatePolicy(endpoint: endpoint, trustedFingerprint: trustedFingerprint),
            minimumTLSVersion: G_TLS_PROTOCOL_VERSION_TLS_1_2
        )
    }

    /// A test can raise the TLS minimum to check that it is enforced.
    init(policy: CertificatePolicy, minimumTLSVersion: GTlsProtocolVersion) {
        self.policy = policy
        self.minimumTLSVersion = minimumTLSVersion
    }

    deinit {
        worker.stop()
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard request.url.scheme == "https" else { throw ProxmoxAPIError.invalidResponse }
        guard g_tls_backend_supports_tls(g_tls_backend_get_default()) != 0 else {
            throw ProxmoxAPIError.secureConnectionFailed
        }

        let exchange = Exchange(request: request, policy: policy, minimumTLSVersion: minimumTLSVersion)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                exchange.continuation = continuation
                if !worker.perform({ exchange.start(on: $0) }) {
                    continuation.resume(throwing: ProxmoxAPIError.cancelled)
                }
            }
        } onCancel: {
            _ = worker.perform { _ in exchange.cancel() }
        }
    }

    public func invalidate() {
        worker.stop()
    }
}

/// A libsoup session belongs to one thread's main context. This gives each
/// connection to a server its own thread, independent of the user interface.
private final class SoupWorker: @unchecked Sendable {
    typealias Session = UnsafeMutablePointer<SoupSession>

    private let context = g_main_context_new()!
    private let lock = NSLock()
    private var isStopped = false

    // Used only on the worker thread.
    private var session: Session?
    private var isFinished = false
    fileprivate var pendingExchanges = 0

    init() {
        let thread = Thread { [self] in run() }
        thread.name = "proxmox-https"
        thread.start()
    }

    deinit {
        g_main_context_unref(context)
    }

    /// Runs `work` on the worker thread. Returns false once stopped.
    func perform(_ work: @escaping (SoupWorker) -> Void) -> Bool {
        lock.withLock {
            guard !isStopped else { return false }
            post(work)
            return true
        }
    }

    func stop() {
        lock.withLock {
            guard !isStopped else { return }
            isStopped = true
            post { worker in
                worker.isFinished = true
                if let session = worker.session { soup_session_abort(session) }
            }
        }
    }

    var activeSession: Session { session! }
    var mainContext: OpaquePointer { context }

    private func post(_ work: @escaping (SoupWorker) -> Void) {
        let box = Unmanaged.passRetained(CallbackBox { [self] in work(self) }).toOpaque()
        let source = g_idle_source_new()
        g_source_set_priority(source, G_PRIORITY_DEFAULT)
        g_source_set_callback(source, { data in
            Unmanaged<CallbackBox>.fromOpaque(data!).takeUnretainedValue().call()
            return 0
        }, box, { Unmanaged<CallbackBox>.fromOpaque($0!).release() })
        g_source_attach(source, context)
        g_source_unref(source)
    }

    private func run() {
        g_main_context_push_thread_default(context)
        let session = soup_session_new()!
        self.session = session
        // Connect directly, as the app promises. An approval must never be
        // able to apply to a proxy's certificate.
        soup_session_set_proxy_resolver(session, nil)
        soup_session_set_timeout(session, 20)
        // A new session has no cookie jar, cache, or logger. Its remaining
        // feature that could keep credentials is removed.
        pvm_disable_soup_auth(session)
        pvm_disable_soup_decompression(session)

        while !isFinished || pendingExchanges > 0 {
            g_main_context_iteration(context, 1)
        }

        g_object_unref(session)
        self.session = nil
        g_main_context_pop_thread_default(context)
    }
}

final class CallbackBox {
    let call: () -> Void
    init(_ call: @escaping () -> Void) { self.call = call }
}

/// One request and its response. Used only on the worker thread once started.
private final class Exchange: @unchecked Sendable {
    var continuation: CheckedContinuation<HTTPResponse, Error>?

    private let request: HTTPRequest
    private let policy: CertificatePolicy
    private let minimumTLSVersion: GTlsProtocolVersion
    private let cancellable = g_cancellable_new()!
    private var message: OpaquePointer?
    private var deadline: UnsafeMutablePointer<GSource>?
    private weak var worker: SoupWorker?
    private var refusedConnection = false
    private var timedOut = false
    private var receivedBytes = 0
    private var interimAnswers = 0

    init(request: HTTPRequest, policy: CertificatePolicy, minimumTLSVersion: GTlsProtocolVersion) {
        self.request = request
        self.policy = policy
        self.minimumTLSVersion = minimumTLSVersion
    }

    deinit {
        g_object_unref(cancellable)
    }

    func cancel() {
        g_cancellable_cancel(cancellable)
    }

    func start(on worker: SoupWorker) {
        guard let message = soup_message_new(request.method, request.url.absoluteString) else {
            continuation?.resume(throwing: ProxmoxAPIError.invalidResponse)
            continuation = nil
            return
        }
        self.worker = worker
        self.message = message
        worker.pendingExchanges += 1

        soup_message_add_flags(message, SOUP_MESSAGE_NO_REDIRECT)
        soup_message_set_force_http1(message, 1)
        let headers = soup_message_get_request_headers(message)
        for (name, value) in request.headers where name != "Content-Type" {
            soup_message_headers_replace(headers, name, value)
        }
        if let body = request.body {
            let bytes = body.withUnsafeBytes { g_bytes_new($0.baseAddress, gsize($0.count)) }
            soup_message_set_request_body_from_bytes(message, request.headers["Content-Type"], bytes)
            g_bytes_unref(bytes)
        }

        let data = Unmanaged.passUnretained(self).toOpaque()
        let onCertificate: @convention(c) (
            OpaquePointer, UnsafeMutablePointer<GTlsCertificate>, GTlsCertificateFlags, UnsafeMutableRawPointer
        ) -> gboolean = { _, certificate, errors, data in
            Unmanaged<Exchange>.fromOpaque(data).takeUnretainedValue().accepts(certificate, errors: errors) ? 1 : 0
        }
        let onEvent: @convention(c) (
            OpaquePointer, GSocketClientEvent, UnsafeMutablePointer<GIOStream>?, UnsafeMutableRawPointer
        ) -> Void = { _, event, stream, data in
            Unmanaged<Exchange>.fromOpaque(data).takeUnretainedValue().handle(event, stream: stream)
        }
        let onData: @convention(c) (OpaquePointer, guint, UnsafeMutableRawPointer) -> Void = { _, size, data in
            Unmanaged<Exchange>.fromOpaque(data).takeUnretainedValue().received(Int(size))
        }
        let onInterim: @convention(c) (OpaquePointer, UnsafeMutableRawPointer) -> Void = { _, data in
            Unmanaged<Exchange>.fromOpaque(data).takeUnretainedValue().receivedInterimAnswer()
        }
        let instance = UnsafeMutableRawPointer(message)
        g_signal_connect_data(instance, "got-informational", unsafeBitCast(onInterim, to: GCallback.self), data, nil, GConnectFlags(rawValue: 0))
        g_signal_connect_data(instance, "got-body-data", unsafeBitCast(onData, to: GCallback.self), data, nil, GConnectFlags(rawValue: 0))
        g_signal_connect_data(instance, "accept-certificate", unsafeBitCast(onCertificate, to: GCallback.self), data, nil, GConnectFlags(rawValue: 0))
        g_signal_connect_data(instance, "network-event", unsafeBitCast(onEvent, to: GCallback.self), data, nil, GConnectFlags(rawValue: 0))

        let deadline = g_timeout_source_new_seconds(30)!
        g_source_set_callback(deadline, { data in
            let exchange = Unmanaged<Exchange>.fromOpaque(data!).takeUnretainedValue()
            exchange.timedOut = true
            exchange.cancel()
            return 0
        }, data, nil)
        g_source_attach(deadline, worker.mainContext)
        self.deadline = deadline

        // The retain is released by the completion callback, which always runs.
        soup_session_send_and_read_async(
            worker.activeSession, message, G_PRIORITY_DEFAULT, cancellable,
            { source, result, data in
                Unmanaged<Exchange>.fromOpaque(data!).takeRetainedValue().finish(source, result)
            },
            Unmanaged.passRetained(self).toOpaque()
        )
    }

    /// Called only for a certificate that failed the system's validation.
    private func accepts(_ certificate: UnsafeMutablePointer<GTlsCertificate>, errors: GTlsCertificateFlags) -> Bool {
        guard let fingerprint = Self.fingerprint(of: certificate) else { return false }
        return policy.acceptsUntrusted(fingerprint: fingerprint, issues: Self.issues(for: errors))
    }

    /// libsoup reads "please wait" answers in a loop of its own, during which the
    /// deadline cannot run. Proxmox sends none.
    private func receivedInterimAnswer() {
        interimAnswers += 1
        if interimAnswers > 10 {
            timedOut = true
            cancel()
        }
    }

    private func received(_ size: Int) {
        receivedBytes += size
        if receivedBytes > HTTPResponse.maximumBodySize { cancel() }
    }

    private func handle(_ event: GSocketClientEvent, stream: UnsafeMutablePointer<GIOStream>?) {
        guard let stream else { return }
        if event == G_SOCKET_CLIENT_TLS_HANDSHAKING {
            pvm_disable_tls_resumption(stream)
        } else if event == G_SOCKET_CLIENT_TLS_HANDSHAKED, !isAcceptable(stream) {
            // libsoup has not written the request yet. Cancelling now closes
            // the connection without sending it.
            refusedConnection = true
            cancel()
        }
    }

    /// Checks the finished handshake again. The minimum TLS version otherwise
    /// depends on the system's GnuTLS configuration and environment.
    private func isAcceptable(_ stream: UnsafeMutablePointer<GIOStream>) -> Bool {
        guard let connection = pvm_as_tls_connection(stream) else { return false }
        let version = g_tls_connection_get_protocol_version(connection)
        guard version.rawValue >= minimumTLSVersion.rawValue,
              version.rawValue <= G_TLS_PROTOCOL_VERSION_TLS_1_3.rawValue,
              let certificate = g_tls_connection_get_peer_certificate(connection) else {
            return false
        }
        let errors = g_tls_connection_get_peer_certificate_errors(connection)
        return errors.rawValue == 0 || accepts(certificate, errors: errors)
    }

    private func finish(_ source: UnsafeMutablePointer<GObject>?, _ result: OpaquePointer?) {
        var error: UnsafeMutablePointer<GError>?
        let session = UnsafeMutableRawPointer(source!).assumingMemoryBound(to: SoupSession.self)
        let bytes = soup_session_send_and_read_finish(session, result, &error)
        let status = Int(soup_message_get_status(message).rawValue)

        let outcome: Result<HTTPResponse, Error>
        if let bytes, !refusedConnection, receivedBytes <= HTTPResponse.maximumBodySize {
            var size: gsize = 0
            let start = g_bytes_get_data(bytes, &size)
            outcome = .success(HTTPResponse(statusCode: status, body: start.map { Data(bytes: $0, count: Int(size)) } ?? Data()))
        } else {
            outcome = .failure(failure(for: error))
        }

        if let bytes { g_bytes_unref(bytes) }
        g_clear_error(&error)
        g_source_destroy(deadline)
        g_source_unref(deadline)
        pvm_disconnect_signals(UnsafeMutableRawPointer(message!), Unmanaged.passUnretained(self).toOpaque())
        g_object_unref(UnsafeMutableRawPointer(message!))
        message = nil
        worker?.pendingExchanges -= 1
        continuation?.resume(with: outcome)
        continuation = nil
    }

    private func failure(for error: UnsafeMutablePointer<GError>?) -> ProxmoxAPIError {
        if let challenge = policy.rejectedChallenge { return .certificateUntrusted(challenge) }
        if refusedConnection || pvm_error_is_tls(error) != 0 { return .secureConnectionFailed }
        if receivedBytes > HTTPResponse.maximumBodySize { return .responseTooLarge }
        if !timedOut, pvm_error_is_cancelled(error) != 0 { return .cancelled }
        return .unreachable
    }

    private static func fingerprint(of certificate: UnsafeMutablePointer<GTlsCertificate>) -> String? {
        guard let digest = pvm_certificate_sha256(certificate) else { return nil }
        defer { g_free(digest) }
        let hex = Array(String(cString: digest))
        guard hex.count == 64 else { return nil }
        return stride(from: 0, to: 64, by: 2).map { String(hex[$0...$0 + 1]) }.joined(separator: ":")
    }

    private static func issues(for errors: GTlsCertificateFlags) -> [String] {
        let descriptions: [(GTlsCertificateFlags, String)] = [
            (G_TLS_CERTIFICATE_UNKNOWN_CA, "It is not issued by an authority this computer trusts."),
            (G_TLS_CERTIFICATE_BAD_IDENTITY, "It is issued for a different host name."),
            (G_TLS_CERTIFICATE_NOT_ACTIVATED, "It is not valid yet. Check this computer's clock."),
            (G_TLS_CERTIFICATE_EXPIRED, "It has expired."),
            (G_TLS_CERTIFICATE_REVOKED, "It has been revoked."),
            (G_TLS_CERTIFICATE_INSECURE, "It uses an insecure algorithm.")
        ]
        let issues = descriptions.filter { errors.rawValue & $0.0.rawValue != 0 }.map(\.1)
        return issues.isEmpty ? ["It did not pass this computer's certificate validation."] : issues
    }
}
