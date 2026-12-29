import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

final class HostResourcesTests: XCTestCase {
    /// pve1 reports everything, pve2 is offline, and pve3 is what an account
    /// without Sys.Audit gets.
    static let response = #"""
    {"data":[
      {"id":"qemu/100","type":"qemu","vmid":100,"name":"web","node":"pve1","status":"running"},
      {"id":"node/pve3","type":"node","node":"pve3","status":"online","level":""},
      {"id":"node/pve2","type":"node","node":"pve2","status":"offline","maxcpu":4,"maxmem":8589934592,"maxdisk":34359738368},
      {"id":"node/pve1","type":"node","node":"pve1","status":"online","cpu":0.125,"maxcpu":8,"mem":4294967296,"maxmem":17179869184,"disk":10737418240,"maxdisk":107374182400,"uptime":262800,"level":""},
      {"id":"storage/pve1/local","type":"storage","storage":"local","node":"pve1","status":"available","shared":0,"disk":1073741824,"maxdisk":10737418240,"plugintype":"dir"},
      {"id":"storage/pve2/local","type":"storage","storage":"local","node":"pve2","status":"unknown","shared":0},
      {"id":"storage/pve2/nas","type":"storage","storage":"nas","node":"pve2","status":"unknown","shared":1},
      {"id":"storage/pve1/nas","type":"storage","storage":"nas","node":"pve1","status":"available","shared":1,"disk":1020054732800,"maxdisk":1099511627776},
      {"id":"storage/pve3/nas","type":"storage","storage":"nas","node":"pve3","status":"available","shared":1,"disk":1020054732800,"maxdisk":1099511627776},
      {"id":"sdn/pve1/localnetwork","type":"sdn","sdn":"localnetwork","node":"pve1","status":"ok"},
      {"id":"lxc/101","type":"lxc","vmid":101,"name":"container","node":"pve1","status":"running"}
    ]}
    """#

    func testHostUsage() throws {
        let hosts = try decode(Self.response).hosts
        XCTAssertEqual(hosts.map(\.name), ["pve1", "pve2", "pve3"])

        let online = hosts[0]
        XCTAssertEqual(online.summary, "Online, up 3 days")
        XCTAssertEqual(online.cpu?.fraction, 0.125)
        XCTAssertEqual(online.cpu?.percentText, "13%")
        XCTAssertEqual(online.cpu?.detail, "8 cores")
        XCTAssertEqual(online.memory?.fraction, 0.25)
        XCTAssertEqual(online.memory?.detail, "\(ByteFormatter.short(4_294_967_296)) / \(ByteFormatter.short(17_179_869_184))")
        XCTAssertEqual(online.systemDisk?.percentText, "10%")
        XCTAssertEqual(online.systemDisk?.isNearlyFull, false)
    }

    func testOfflineHostAndMissingPermissionShowNoNumbers() throws {
        let hosts = try decode(Self.response).hosts
        XCTAssertEqual(hosts[1].summary, "Offline")
        XCTAssertFalse(hosts[1].hasUsage)

        XCTAssertTrue(hosts[2].isOnline)
        XCTAssertFalse(hosts[2].hasUsage)
        XCTAssertTrue(hosts[2].summary.contains("Sys.Audit"))
    }

    func testSharedStorageIsListedOnceAndLocalStoragePerHost() throws {
        let storages = try decode(Self.response).storages
        XCTAssertEqual(storages.map(\.id), ["pve1/local", "pve2/local", "nas"])
        XCTAssertEqual(storages.map(\.location), ["pve1", "pve2", "Shared"])
        XCTAssertEqual(storages[0].usage?.percentText, "10%")
        XCTAssertNil(storages[1].usage)
        // Taken from a node that can reach it, not from the first one listed.
        XCTAssertEqual(storages[2].usage?.percentText, "93%")
        XCTAssertEqual(storages[2].usage?.isNearlyFull, true)
    }

    func testUnexpectedHostDataDoesNotHideVirtualMachines() throws {
        let inventory = try decode(#"""
        {"data":[
          {"type":"node","node":"pve","status":"online","cpu":"busy"},
          {"type":"storage","storage":7},
          {"type":"something-new","value":{"a":1}},
          {"type":"node","node":"odd","status":"online","cpu":1.7,"maxcpu":1,"mem":5,"maxmem":0,"uptime":59},
          {"type":"qemu","vmid":100,"name":"web","node":"pve","status":"running"}
        ]}
        """#)
        XCTAssertEqual(inventory.virtualMachines.map(\.name), ["web"])
        XCTAssertEqual(inventory.hosts.map(\.name), ["odd"])
        XCTAssertEqual(inventory.hosts[0].cpu?.percentText, "100%")
        XCTAssertEqual(inventory.hosts[0].cpu?.detail, "1 core")
        XCTAssertNil(inventory.hosts[0].memory)
        XCTAssertEqual(inventory.hosts[0].summary, "Online, up 1 minute")
        XCTAssertTrue(inventory.storages.isEmpty)
    }

    func testAbsurdNumbersFromTheServerAreHandled() throws {
        for value in ["1e300", "-1e300", "-4", "9223372036854775807"] {
            let inventory = try decode(#"{"data":[{"type":"node","node":"pve","status":"online","cpu":\#(value),"maxcpu":\#(value)}]}"#)
            XCTAssertEqual(inventory.hosts.count, 1)
            XCTAssertNil(inventory.hosts[0].cpu)
        }
    }

    private struct Response: Decodable { let data: [ResourceEntry] }

    private func decode(_ json: String) throws -> ResourceInventory {
        ResourceInventory(entries: try JSONDecoder().decode(Response.self, from: Data(json.utf8)).data)
    }
}
