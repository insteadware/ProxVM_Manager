import Foundation

/// How full something is, with the text both apps show for it.
public struct ResourceUsage: Equatable, Sendable {
    /// From 0 to 1.
    public let fraction: Double
    /// The absolute amount, such as "6 GB / 16 GB" or "8 cores".
    public let detail: String

    public var percentText: String { "\(Int((fraction * 100).rounded()))%" }
    public var isNearlyFull: Bool { fraction >= 0.9 }

    init?(fraction: Double?, detail: String) {
        guard let fraction, fraction.isFinite else { return nil }
        self.fraction = min(max(fraction, 0), 1)
        self.detail = detail
    }

    init?(used: Int64?, total: Int64?) {
        guard let used, let total, total > 0 else { return nil }
        self.init(
            fraction: Double(used) / Double(total),
            detail: "\(ByteFormatter.short(used)) / \(ByteFormatter.short(total))"
        )
    }
}

public struct HostNode: Identifiable, Equatable, Sendable {
    public let name: String
    public let status: String
    /// `nil` when Proxmox reports no value, for example without permission.
    public let cpu: ResourceUsage?
    public let memory: ResourceUsage?
    public let systemDisk: ResourceUsage?
    public let uptime: Int64

    public var id: String { name }
    public var isOnline: Bool { status == "online" }
    public var hasUsage: Bool { cpu != nil || memory != nil || systemDisk != nil }

    /// Such as "Online, up 3 days", or why there are no numbers.
    public var summary: String {
        guard isOnline else { return status.prefix(1).uppercased() + status.dropFirst() }
        guard hasUsage else { return "Online. Your account needs the Sys.Audit permission to see its usage." }
        guard uptime > 0 else { return "Online" }
        let (value, unit): (Int64, String) = switch uptime {
        case 86_400...: (uptime / 86_400, "day")
        case 3_600...: (uptime / 3_600, "hour")
        default: (max(uptime / 60, 1), "minute")
        }
        return "Online, up \(value) \(unit)\(value == 1 ? "" : "s")"
    }

    init(resource: NodeResource) {
        name = String(resource.node.prefix(VirtualMachine.maximumTextLength))
        status = resource.status ?? "unknown"
        // An absurd number from the server must not stop the app.
        let cores = resource.maxcpu.flatMap { (0...1_000_000).contains($0) ? Int($0) : nil } ?? 0
        // Proxmox leaves out the core count, and sends no usage, when the
        // account may not see this node's statistics.
        cpu = cores > 0
            ? ResourceUsage(fraction: resource.cpu, detail: "\(cores) \(cores == 1 ? "core" : "cores")")
            : nil
        memory = ResourceUsage(used: resource.mem, total: resource.maxmem)
        systemDisk = ResourceUsage(used: resource.disk, total: resource.maxdisk)
        uptime = resource.uptime ?? 0
    }
}

public struct HostStorage: Identifiable, Equatable, Sendable {
    public let name: String
    /// The node it belongs to, or `nil` for storage shared between nodes.
    public let node: String?
    /// `nil` when the storage is unavailable or its size is unknown.
    public let usage: ResourceUsage?

    public var id: String { node.map { "\($0)/\(name)" } ?? name }
    public var location: String { node ?? "Shared" }

    init(resource: StorageResource) {
        name = String(resource.storage.prefix(VirtualMachine.maximumTextLength))
        node = resource.shared?.value == true ? nil : String(resource.node.prefix(VirtualMachine.maximumTextLength))
        usage = resource.status == "available" ? ResourceUsage(used: resource.disk, total: resource.maxdisk) : nil
    }

    /// Proxmox lists shared storage once for every node. Keep one entry, and
    /// prefer one from a node that can reach it.
    static func merged(_ resources: [StorageResource]) -> [HostStorage] {
        var byID: [String: HostStorage] = [:]
        for storage in resources.map(HostStorage.init(resource:)) where byID[storage.id]?.usage == nil {
            byID[storage.id] = storage
        }
        return byID.values.sorted { ($0.name, $0.location) < ($1.name, $1.location) }
    }
}

/// Everything the inventory screen shows, from one Proxmox response.
struct ResourceInventory: Equatable {
    /// More than the largest clusters have. Showing far more would freeze the app.
    static let maximumEntries = 10_000

    var virtualMachines: [VirtualMachine] = []
    var hosts: [HostNode] = []
    var storages: [HostStorage] = []

    init(entries: [ResourceEntry]) {
        var storageResources: [StorageResource] = []
        for entry in entries {
            switch entry {
            case .virtualMachine(let resource):
                if let vm = VirtualMachine(resource: resource) { virtualMachines.append(vm) }
            case .node(let resource):
                hosts.append(HostNode(resource: resource))
            case .storage(let resource):
                storageResources.append(resource)
            case .other:
                break
            }
        }
        hosts.sort { $0.name < $1.name }
        storages = HostStorage.merged(storageResources)
    }
}

struct NodeResource: Decodable {
    let node: String
    let status: String?
    let cpu: Double?
    let maxcpu: Double?
    let mem: Int64?
    let maxmem: Int64?
    let disk: Int64?
    let maxdisk: Int64?
    let uptime: Int64?
}

struct StorageResource: Decodable {
    let storage: String
    let node: String
    let status: String?
    let shared: FlexibleBool?
    let disk: Int64?
    let maxdisk: Int64?
}

/// One entry of Proxmox's resource list, which mixes several types.
enum ResourceEntry: Decodable {
    case virtualMachine(VMResource)
    case node(NodeResource)
    case storage(StorageResource)
    case other

    private enum CodingKeys: String, CodingKey { case type }

    init(from decoder: Decoder) throws {
        switch try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .type) {
        case "qemu":
            self = .virtualMachine(try VMResource(from: decoder))
        case "node":
            // Statistics are extra. An unexpected value there must not take
            // the list of virtual machines away.
            self = (try? NodeResource(from: decoder)).map(Self.node) ?? .other
        case "storage":
            self = (try? StorageResource(from: decoder)).map(Self.storage) ?? .other
        default:
            self = .other
        }
    }
}

enum ByteFormatter {
    static func short(_ value: Int64) -> String {
        // The formatter would write "Zero KB".
        value == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: value, countStyle: .binary)
            .replacingOccurrences(of: "bytes", with: "B")
    }
}
