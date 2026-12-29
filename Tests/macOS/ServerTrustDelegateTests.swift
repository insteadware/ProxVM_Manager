import Security
import XCTest
@testable import ProxVMManager

final class ServerTrustDelegateTests: XCTestCase {
    func testProductionAssessmentChecksSystemTrustBeforeOfferingFingerprintApproval() throws {
        let (trust, certificate) = try TestCertificate.makeTrust()

        switch ServerTrustDelegate.assess(trust: trust, endpoint: "pve.test:8006") {
        case .approvalRequired(let challenge):
            XCTAssertEqual(challenge.endpoint, "pve.test:8006")
            XCTAssertEqual(challenge.fingerprint, TestCertificate.fingerprint)
            XCTAssertFalse(challenge.issues.isEmpty)
            XCTAssertEqual(ServerTrustDelegate.fingerprint(for: certificate), TestCertificate.fingerprint)
        case .systemTrusted:
            XCTFail("The synthetic self-signed certificate unexpectedly passed system validation")
        case .certificateUnavailable:
            XCTFail("The synthetic certificate chain could not be read")
        }

        // Anchor only this local SecTrust object. This does not modify the
        // user's login or system keychains and tests the normal trusted path.
        let status = SecTrustSetAnchorCertificates(trust, [certificate] as CFArray)
        XCTAssertEqual(status, errSecSuccess)
        XCTAssertEqual(SecTrustSetAnchorCertificatesOnly(trust, true), errSecSuccess)

        guard case .systemTrusted = ServerTrustDelegate.assess(trust: trust, endpoint: "pve.test:8006") else {
            XCTFail("The explicitly anchored test certificate did not exercise the trusted path")
            return
        }
    }

    func testUnknownCertificateIsRefusedAndRecordedAsFirstUse() throws {
        let delegate = try makeDelegate(trustedFingerprint: nil)

        XCTAssertFalse(delegate.accepts(try TestCertificate.makeTrust().0))

        let challenge = try XCTUnwrap(delegate.rejectedChallenge)
        XCTAssertEqual(challenge.endpoint, "pve.test:8006")
        XCTAssertEqual(challenge.fingerprint, TestCertificate.fingerprint)
        XCTAssertFalse(challenge.isCertificateChange)
    }

    func testApprovedCertificateIsAcceptedWithoutAnotherPrompt() throws {
        let delegate = try makeDelegate(trustedFingerprint: TestCertificate.fingerprint)

        XCTAssertTrue(delegate.accepts(try TestCertificate.makeTrust().0))
        XCTAssertNil(delegate.rejectedChallenge)
    }

    func testDifferentCertificateIsRefusedAndReportedAsChange() throws {
        let delegate = try makeDelegate(trustedFingerprint: "AA:BB")

        XCTAssertFalse(delegate.accepts(try TestCertificate.makeTrust().0))

        let challenge = try XCTUnwrap(delegate.rejectedChallenge)
        XCTAssertTrue(challenge.isCertificateChange)
        XCTAssertEqual(challenge.previousFingerprint, "AA:BB")
        XCTAssertEqual(challenge.fingerprint, TestCertificate.fingerprint)
    }

    func testApprovalMatchesOnlyTheConfiguredHostAndPort() throws {
        let endpoint = try ProxmoxEndpoint(host: "PVE.test.", port: 8006)
        XCTAssertTrue(endpoint.matches(challengeHost: "pve.test", port: 8006))
        XCTAssertFalse(endpoint.matches(challengeHost: "pve.test", port: 443))
        XCTAssertFalse(endpoint.matches(challengeHost: "proxy.test", port: 8006))
        XCTAssertFalse(endpoint.matches(challengeHost: "pve.test.evil.example", port: 8006))

        let ipv6 = try ProxmoxEndpoint(host: "2001:DB8::10", port: 8006)
        XCTAssertTrue(ipv6.matches(challengeHost: "[2001:0db8:0::10]", port: 8006))
        XCTAssertFalse(ipv6.matches(challengeHost: "2001:db8::11", port: 8006))
    }

    private func makeDelegate(trustedFingerprint: String?) throws -> ServerTrustDelegate {
        ServerTrustDelegate(
            endpoint: try ProxmoxEndpoint(host: "pve.test", port: 8006),
            trustedFingerprint: trustedFingerprint
        )
    }
}

/// Synthetic self-signed certificate shared by the trust-related tests.
enum TestCertificate {
    static func makeTrust() throws -> (SecTrust, SecCertificate) {
        let data = try XCTUnwrap(Data(base64Encoded: certificateBase64))
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, data as CFData))
        let policy = SecPolicyCreateSSL(true, "pve.test" as CFString)
        var trust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(certificate, policy, &trust), errSecSuccess)
        let createdTrust = try XCTUnwrap(trust)
        XCTAssertEqual(SecTrustSetVerifyDate(createdTrust, verificationDate as CFDate), errSecSuccess)
        return (createdTrust, certificate)
    }

    static let fingerprint = "E6:60:9C:E8:72:A6:80:41:64:F8:E5:B4:6E:DB:9F:FF:B4:D1:8A:E3:49:BA:05:6C:58:5B:C0:AE:1E:66:8C:8B"

    // macOS never trusts a TLS certificate valid for much more than two years,
    // so this one lasts a year and is always evaluated inside that year:
    // 2026-12-28 to 2027-12-28, checked as of 2027-06-01.
    private static let verificationDate = Date(timeIntervalSince1970: 1_811_808_000)

    // Public, synthetic test certificate only. Its private key was discarded.
    private static let certificateBase64 = "MIIDBTCCAe2gAwIBAgIJANCzacdjjkXCMA0GCSqGSIb3DQEBCwUAMBMxETAPBgNVBAMMCHB2ZS50ZXN0MB4XDTI2MTIyODE0MDQ0NloXDTI3MTIyODE0MDQ0NlowEzERMA8GA1UEAwwIcHZlLnRlc3QwggEiMA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQDRk2dIND8iMDQuTej5h5M741moaWqSaePGpo06ojLO4EHy+vdEJm6egzmGfqDX5OXqIMf65IjPty64ujG/qTcSCpkVW/CdzOliIIA0u/jYD8h8n+jAwMYoj4QCj+nzNcqRSdYn7pkkgc65+ww+IBhHbT/aF0hd5TjJW0Rt1mSjJdg1hsR/bqj2RX5BiRaFnqRAWAHaWSGA18+xwpfr7WLbbgfRPdCLKFpvgCxIqlPfchDVmDhJdOITY++/RG7f0pGDZ3sr3hsYPLnMqrqRVr0x80AuvLebKCJOpLYaC+nHD2I/PkPCx+SuAh7giWhHnkmtAE+HLE/lZJq2RppHYuz3AgMBAAGjXDBaMB0GA1UdDgQWBBRK6vpsmwFwPNL+vfi95+2/ZQK9hjAPBgNVHRMBAf8EBTADAQH/MBMGA1UdEQQMMAqCCHB2ZS50ZXN0MBMGA1UdJQQMMAoGCCsGAQUFBwMBMA0GCSqGSIb3DQEBCwUAA4IBAQAyxI/JxRucZW9cbgUXIzRptKg/0KPQuIZzYE7QlcI73mi8fX38U3nfMdadfhT7SnO0v894ZN8b/cXWKKCfBOr8fPMxtfwRcLJVXG7Nr/DLee2oC+GUP/qpiqIat0YaBapgYFjjNyPDmtNUC2xJaQDDGHwflEGojE1vaSAm/jSiiHFrWOvPyGtRNm6AROXXKSMY+Px8JBnov70NXOZu3Hc5Mqtrdz6GV1Cjvl6xSXv5I9HUSCOlZsmp3NDPdPqRFagS22qzfCSLhOImsojMdRrZIjWnrtW8lRrFR7cDDwtnix2UJFR33SVBYBdcw2seDLgfyeivt26UoWu81QZs8k/U"
}
