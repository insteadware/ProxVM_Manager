import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

final class VirtualMachineTests: XCTestCase {
    func testFiltersContainersAndTemplatesAndDecodesQEMU() throws {
        let json = #"""
        [
          {"id":"qemu/100","type":"qemu","vmid":100,"name":"build-server","node":"pve","status":"running","cpu":0.125,"maxcpu":4,"mem":2147483648,"maxmem":8589934592,"disk":10737418240,"maxdisk":34359738368,"uptime":90061,"tags":"lab;linux","template":0},
          {"id":"qemu/101","type":"qemu","vmid":101,"name":"golden","node":"pve","status":"stopped","template":1},
          {"id":"lxc/102","type":"lxc","vmid":102,"name":"container","node":"pve","status":"running","template":false},
          {"id":"qemu/103","type":"qemu","vmid":103,"node":"pve-two","status":"stopped"}
        ]
        """#
        let resources = try JSONDecoder().decode([VMResource].self, from: Data(json.utf8))
        let vms = resources.compactMap(VirtualMachine.init(resource:))

        XCTAssertEqual(vms.map(\.vmid), [100, 103])
        let running = try XCTUnwrap(vms.first)
        XCTAssertEqual(running.id, "pve/100")
        XCTAssertEqual(running.cpuUtilization, 0.125)
        XCTAssertEqual(running.cpuCount, 4)
        XCTAssertEqual(running.tags, ["lab", "linux"])
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(vms.last?.name, "VM 103")
        XCTAssertTrue(vms.last?.isStopped == true)
    }

    func testLifecycleAvailability() throws {
        let stopped = VirtualMachine(id: "pve/100", vmid: 100, name: "test", node: "pve", status: "stopped")
        let running = VirtualMachine(id: "pve/100", vmid: 100, name: "test", node: "pve", status: "running")

        XCTAssertTrue(VMAction.start.isAvailable(stopped))
        XCTAssertFalse(VMAction.shutdown.isAvailable(stopped))
        XCTAssertTrue(VMAction.shutdown.isAvailable(running))
        XCTAssertTrue(VMAction.reboot.isAvailable(running))
        XCTAssertTrue(VMAction.stop.isAvailable(running))
        XCTAssertFalse(VMAction.start.isAvailable(running))
    }
}
