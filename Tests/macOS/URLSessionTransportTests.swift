import Foundation
import XCTest
@testable import ProxVMManager

final class URLSessionTransportTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testRequestReachesURLSessionUnchanged() async throws {
        MockURLProtocol.enqueue(.success(403, #"{"data":null}"#))
        let transport = URLSessionTransport(urlSession: Self.makeSession())
        let url = try XCTUnwrap(URL(string: "https://[2001:db8::10]:8006/api2/json/nodes/pve/tasks/UPID%3Apve%3A/status"))

        let response = try await transport.send(HTTPRequest(
            method: "POST",
            url: url,
            headers: ["Cookie": "PVEAuthCookie=PVE:synthetic-ticket", "CSRFPreventionToken": "synthetic-csrf", "Cache-Control": "no-store"],
            body: Data("a=b".utf8)
        ))

        XCTAssertEqual(response.statusCode, 403)
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), #"{"data":null}"#)
        let request = try XCTUnwrap(MockURLProtocol.recordedRequests().first)
        XCTAssertEqual(request.url, url)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "PVEAuthCookie=PVE:synthetic-ticket")
        XCTAssertEqual(request.value(forHTTPHeaderField: "CSRFPreventionToken"), "synthetic-csrf")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        transport.invalidate()
    }

    func testOversizedResponseIsDiscarded() async throws {
        let url = try XCTUnwrap(URL(string: "https://pve.test:8006/"))
        MockURLProtocol.enqueue(
            .success(200, String(repeating: "x", count: HTTPResponse.maximumBodySize)),
            .success(200, String(repeating: "x", count: HTTPResponse.maximumBodySize + 1))
        )
        let transport = URLSessionTransport(urlSession: Self.makeSession())
        let largest = try await transport.send(HTTPRequest(method: "GET", url: url))
        XCTAssertEqual(largest.body.count, HTTPResponse.maximumBodySize)
        do {
            _ = try await transport.send(HTTPRequest(method: "GET", url: url))
            XCTFail("An oversized response was accepted")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .responseTooLarge)
        }
        transport.invalidate()
    }

    func testLaunchArgumentsCannotApproveACertificate() throws {
        let endpoint = try ProxmoxEndpoint(host: "planted.test", port: 8006)
        let original = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        UserDefaults.standard.setVolatileDomain(
            [ConnectionPreferencesStore.trustedCertificatesKey: [endpoint.trustKey: "AA:BB"]],
            forName: UserDefaults.argumentDomain
        )
        XCTAssertEqual(ConnectionPreferencesStore(defaults: UserDefaults.standard).trustedFingerprint(for: endpoint), "AA:BB")
        XCTAssertNil(ConnectionPreferencesStore(defaults: AppPreferences()).trustedFingerprint(for: endpoint))
    }

    func testAppPreferencesReadBackWhatTheySave() {
        let preferences = AppPreferences()
        let key = "test.\(UUID().uuidString)"
        defer { _ = preferences.removeObjects(forKeys: [key]) }
        preferences.set(["a": "b"], forKey: key)
        XCTAssertEqual(preferences.object(forKey: key) as? [String: String], ["a": "b"])
        XCTAssertTrue(preferences.removeObjects(forKeys: [key]))
        XCTAssertNil(preferences.object(forKey: key))
    }

    func testRefusedCertificateIsReportedInsteadOfCancellation() async throws {
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        let delegate = ServerTrustDelegate(endpoint: endpoint, trustedFingerprint: nil)
        XCTAssertFalse(delegate.accepts(try TestCertificate.makeTrust().0))
        let client = ProxmoxAPIClient(
            endpoint: endpoint,
            transport: URLSessionTransport(urlSession: Self.makeSession(), trustDelegate: delegate)
        )

        do {
            try await client.authenticate(username: "user@pve", password: "synthetic-password")
            XCTFail("A refused certificate unexpectedly allowed authentication")
        } catch {
            let challenge = try XCTUnwrap(delegate.rejectedChallenge)
            XCTAssertEqual(error as? ProxmoxAPIError, .certificateUntrusted(challenge))
            XCTAssertEqual((error as? ProxmoxAPIError)?.endsSession, true)
        }
        await client.disconnect()
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }
}

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    enum Stub {
        case success(Int, String)
    }

    private static let lock = NSLock()
    private static var stubs: [Stub] = []
    private static var requests: [URLRequest] = []

    static func enqueue(_ stubs: Stub...) {
        lock.lock()
        self.stubs = stubs
        requests = []
        lock.unlock()
    }

    static func recordedRequests() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    static func reset() {
        lock.lock()
        stubs = []
        requests = []
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.requests.append(request)
        let stub = Self.stubs.isEmpty ? nil : Self.stubs.removeFirst()
        Self.lock.unlock()

        guard case let .success(status, body)? = stub,
              let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
