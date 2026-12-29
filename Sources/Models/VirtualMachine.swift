import Foundation

public struct VirtualMachine: Identifiable, Equatable {
    public let id: String
    public let vmid: Int
    public let name: String
    public let node: String
    public let status: String
    public let cpuUtilization: Double?
    public let cpuCount: Double?
    public let memoryUsed: Int64?
    public let memoryTotal: Int64?
    public let rootDiskUsed: Int64?
    public let rootDiskTotal: Int64?
    public let uptime: Int64
    public let tags: [String]
    public let lock: String?

    public var isRunning: Bool { status == "running" }
    public var isStopped: Bool { status == "stopped" }

    /// Proxmox names are much shorter. This only stops a server from sending
    /// text that no window can show.
    static let maximumTextLength = 256

    init?(resource: VMResource) {
        guard resource.type == "qemu",
              resource.template?.value != true,
              let vmid = resource.vmid,
              let node = resource.node,
              !node.isEmpty,
              node.utf8.count <= Self.maximumTextLength else {
            return nil
        }

        self.vmid = vmid
        self.node = node
        self.id = "\(node)/\(vmid)"
        self.name = resource.name?.isEmpty == false ? String(resource.name!.prefix(Self.maximumTextLength)) : "VM \(vmid)"
        self.status = String((resource.status ?? "unknown").prefix(Self.maximumTextLength))
        self.cpuUtilization = resource.cpu
        self.cpuCount = resource.maxcpu
        self.memoryUsed = resource.mem
        self.memoryTotal = resource.maxmem
        self.rootDiskUsed = resource.disk
        self.rootDiskTotal = resource.maxdisk
        self.uptime = resource.uptime ?? 0
        self.tags = resource.tags?
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty } ?? []
        self.lock = resource.lock.map { String($0.prefix(Self.maximumTextLength)) }
    }

    init(
        id: String,
        vmid: Int,
        name: String,
        node: String,
        status: String,
        cpuUtilization: Double? = nil,
        cpuCount: Double? = nil,
        memoryUsed: Int64? = nil,
        memoryTotal: Int64? = nil,
        rootDiskUsed: Int64? = nil,
        rootDiskTotal: Int64? = nil,
        uptime: Int64 = 0,
        tags: [String] = [],
        lock: String? = nil
    ) {
        self.id = id
        self.vmid = vmid
        self.name = name
        self.node = node
        self.status = status
        self.cpuUtilization = cpuUtilization
        self.cpuCount = cpuCount
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.rootDiskUsed = rootDiskUsed
        self.rootDiskTotal = rootDiskTotal
        self.uptime = uptime
        self.tags = tags
        self.lock = lock
    }
}

struct VMResource: Decodable {
    let id: String?
    let type: String
    let vmid: Int?
    let name: String?
    let node: String?
    let status: String?
    let cpu: Double?
    let maxcpu: Double?
    let mem: Int64?
    let maxmem: Int64?
    let disk: Int64?
    let maxdisk: Int64?
    let uptime: Int64?
    let tags: String?
    let lock: String?
    let template: FlexibleBool?
}

/// Proxmox has returned booleans as JSON booleans and as 0/1 in different
/// versions. Accept both without weakening decoding for the remaining fields.
struct FlexibleBool: Decodable, Equatable {
    let value: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self.value = value
        } else if let value = try? container.decode(Int.self) {
            self.value = value != 0
        } else if let value = try? container.decode(String.self) {
            self.value = value == "1" || value.lowercased() == "true"
        } else {
            throw DecodingError.typeMismatch(
                Bool.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Expected a boolean, integer, or string")
            )
        }
    }
}
