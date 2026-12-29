import Foundation
import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

final class ProxmoxAPIClientTests: XCTestCase {
    func testAuthenticationInventoryAndActionHeaders() async throws {
        let authJSON = #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf","username":"user@pve"}}"#
        let resourcesJSON = #"{"data":[{"id":"qemu/100","type":"qemu","vmid":100,"name":"test-vm","node":"pve","status":"stopped"}]}"#
        let upid = "UPID:pve:00000001:00000001:00000001:qmstart:100:user@pve:"
        let transport = StubTransport(
            .success(200, authJSON),
            .success(200, resourcesJSON),
            .success(200, #"{"data":"UPID:pve:00000001:00000001:00000001:qmstart:100:user@pve:"}"#),
            .success(200, #"{"data":{"status":"stopped","exitstatus":"OK"}}"#)
        )

        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        let client = ProxmoxAPIClient(endpoint: endpoint, transport: transport)
        try await client.authenticate(username: "user@pve", password: "synthetic-password-never-real")
        let vms = try await client.listResources().virtualMachines
        let vm = try XCTUnwrap(vms.first)
        let outcome = try await client.perform(.start, on: vm)
        XCTAssertEqual(outcome, .succeeded)

        let requests = transport.recordedRequests()
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(requests[0].url.path, "/api2/json/access/ticket")
        XCTAssertEqual(requests[1].headers["Cookie"], "PVEAuthCookie=PVE:synthetic-ticket")
        XCTAssertNil(requests[1].headers["CSRFPreventionToken"])
        XCTAssertEqual(requests[2].url.path, "/api2/json/nodes/pve/qemu/100/status/start")
        XCTAssertEqual(requests[2].method, "POST")
        XCTAssertEqual(requests[2].headers["Cookie"], "PVEAuthCookie=PVE:synthetic-ticket")
        XCTAssertEqual(requests[2].headers["CSRFPreventionToken"], "synthetic-csrf")
        XCTAssertEqual(requests[2].headers["Cache-Control"], "no-store")
        XCTAssertEqual(requests[3].method, "GET")
        XCTAssertTrue(requests[3].url.absoluteString.contains("tasks/UPID%3Apve%3A"))
        XCTAssertEqual(ProxmoxTaskID(upid, expectedNode: "pve")?.node, "pve")
        XCTAssertNil(ProxmoxTaskID(upid, expectedNode: "another-node"))

        await client.disconnect()
        do {
            _ = try await client.listResources()
            XCTFail("Disconnected client unexpectedly retained credentials")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .sessionExpired)
        }
    }

    func testTicketsThatCouldChangeARequestAreRefused() async throws {
        for bad in ["a\\r\\nX-Evil: 1", "a\\nb", "a; other=1", "a;b", "a b", "", String(repeating: "a", count: 8193)] {
            for body in [#"{"data":{"ticket":"\#(bad)","CSRFPreventionToken":"ok"}}"#, #"{"data":{"ticket":"ok","CSRFPreventionToken":"\#(bad)"}}"#] {
                let client = ProxmoxAPIClient(endpoint: try ProxmoxEndpoint(host: "pve.test", port: 8006), transport: StubTransport(.success(200, body)))
                do {
                    try await client.authenticate(username: "user@pve", password: "synthetic-password")
                    XCTFail("Accepted \(bad.prefix(20))")
                } catch {
                    XCTAssertEqual(error as? ProxmoxAPIError, .malformedResponse)
                }
            }
        }
        // The shape of real tickets, which contain the user's name.
        for user in ["user@pve", "j\u{f6}rg@example.com"] {
            let real = #"{"data":{"ticket":"PVE:\#(user):6AB3C2F1::dGVzdC90ZXN0K3Rlc3Q=","CSRFPreventionToken":"6AB3C2F1:dGVzdC90ZXN0K3Rlc3Q="}}"#
            let client = ProxmoxAPIClient(endpoint: try ProxmoxEndpoint(host: "pve.test", port: 8006), transport: StubTransport(.success(200, real)))
            try await client.authenticate(username: user, password: "synthetic-password")
        }
    }

    func testHugeInventoriesAndOddNodeNamesAreRefused() async throws {
        let entry = #"{"type":"qemu","vmid":1,"node":"pve"}"#
        func inventory(_ count: Int) -> StubTransport.Stub { .success(200, #"{"data":["# + Array(repeating: entry, count: count).joined(separator: ",") + "]}") }
        let transport = StubTransport(
            .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
            inventory(ResourceInventory.maximumEntries), inventory(ResourceInventory.maximumEntries + 1)
        )
        let client = ProxmoxAPIClient(endpoint: try ProxmoxEndpoint(host: "pve.test", port: 8006), transport: transport)
        try await client.authenticate(username: "user@pve", password: "synthetic-password")
        let largest = try await client.listResources()
        XCTAssertEqual(largest.virtualMachines.count, ResourceInventory.maximumEntries)
        do {
            _ = try await client.listResources()
            XCTFail("A huge inventory was accepted")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .responseTooLarge)
        }
        for node in [".", ".."] {
            do {
                _ = try await client.perform(.stop, on: VirtualMachine(id: "x", vmid: 1, name: "x", node: node, status: "running"))
                XCTFail("Accepted the node name \(node)")
            } catch {
                XCTAssertEqual(error as? ProxmoxAPIError, .malformedResponse)
            }
        }
        XCTAssertEqual(transport.recordedRequests().count, 3)
    }

    func testRequestsReachAnIPv6Endpoint() async throws {
        let transport = StubTransport(
            .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
            .success(200, #"{"data":[]}"#)
        )
        let endpoint = try ProxmoxEndpoint(host: "2001:db8::10", port: 8006)
        let client = ProxmoxAPIClient(endpoint: endpoint, transport: transport)
        try await client.authenticate(username: "user@pve", password: "synthetic-password")
        _ = try await client.listResources()

        XCTAssertEqual(transport.recordedRequests().map { $0.url.absoluteString }, [
            "https://[2001:db8::10]:8006/api2/json/access/ticket",
            "https://[2001:db8::10]:8006/api2/json/cluster/resources"
        ])
        await client.disconnect()
    }

    func testAuthenticationFailureDoesNotExposeResponseBody() async {
        let transport = StubTransport(.success(401, #"{"data":null,"errors":{"password":"synthetic-sensitive-body"}}"#))
        let endpoint = try! ProxmoxEndpoint(host: "pve.test", port: 8006)
        let client = ProxmoxAPIClient(endpoint: endpoint, transport: transport)

        do {
            try await client.authenticate(username: "user@pve", password: "synthetic-password")
            XCTFail("Authentication unexpectedly succeeded")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .authenticationFailed)
            XCTAssertFalse(error.localizedDescription.contains("synthetic-sensitive-body"))
        }
        await client.disconnect()
    }

    func testFailedTaskIsReturnedAsFailure() async throws {
        let transport = StubTransport(
            .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
            .success(200, #"{"data":"UPID:pve:1:1:1:qmshutdown:100:user@pve:"}"#),
            .success(200, #"{"data":{"status":"stopped","exitstatus":"VM is locked"}}"#)
        )
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        let client = ProxmoxAPIClient(endpoint: endpoint, transport: transport)
        try await client.authenticate(username: "user@pve", password: "synthetic-password")
        let vm = VirtualMachine(id: "pve/100", vmid: 100, name: "test", node: "pve", status: "running")

        let outcome = try await client.perform(.shutdown, on: vm)
        XCTAssertEqual(outcome, .failed)
        await client.disconnect()
    }

    func testSecondFactorRequirementIsNotBypassed() async {
        let transport = StubTransport(.success(200, #"{"data":{"NeedTFA":1,"username":"user@pve"}}"#))
        let endpoint = try! ProxmoxEndpoint(host: "pve.test", port: 8006)
        let client = ProxmoxAPIClient(endpoint: endpoint, transport: transport)

        do {
            try await client.authenticate(username: "user@pve", password: "synthetic-password")
            XCTFail("Second-factor requirement was bypassed")
        } catch {
            XCTAssertEqual(error as? ProxmoxAPIError, .twoFactorRequired)
        }
        await client.disconnect()
    }

    func testGuestNetworkResponseDecodingAndRequestPath() async throws {
        let transport = StubTransport(
            .success(200, #"{"data":{"ticket":"PVE:synthetic-ticket","CSRFPreventionToken":"synthetic-csrf"}}"#),
            .success(200, #"{"data":{"result":[{"name":"eth0","ip-addresses":[{"ip-address":"192.0.2.20","ip-address-type":"ipv4"},{"ip-address":"2001:db8::20","ip-address-type":"ipv6"}]},{"name":"eth1"}]}}"#)
        )
        let endpoint = try ProxmoxEndpoint(host: "pve.test", port: 8006)
        let client = ProxmoxAPIClient(endpoint: endpoint, transport: transport)
        try await client.authenticate(username: "user@pve", password: "synthetic-password")
        let vm = VirtualMachine(id: "pve/100", vmid: 100, name: "test", node: "pve", status: "running")

        let addresses = try await client.guestNetworkAddresses(for: vm)

        XCTAssertEqual(addresses, ["192.0.2.20", "2001:db8::20"])
        let requests = transport.recordedRequests()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].url.path, "/api2/json/nodes/pve/qemu/100/agent/network-get-interfaces")
        XCTAssertEqual(requests[1].method, "GET")
        XCTAssertEqual(requests[1].headers["Cookie"], "PVEAuthCookie=PVE:synthetic-ticket")
        XCTAssertNil(requests[1].headers["CSRFPreventionToken"])
        await client.disconnect()
    }
}
