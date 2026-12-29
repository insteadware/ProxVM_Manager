import Foundation

struct ProxmoxTaskID: Equatable {
    let rawValue: String
    let node: String

    init?(_ rawValue: String, expectedNode: String) {
        let parts = rawValue.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 3,
              parts[0] == "UPID",
              parts[1] == Substring(expectedNode),
              !parts[2].isEmpty,
              rawValue.utf8.count <= 1024 else {
            return nil
        }
        self.rawValue = rawValue
        self.node = expectedNode
    }
}

struct ProxmoxTaskStatus: Decodable, Equatable {
    let status: String
    let exitStatus: String?

    enum CodingKeys: String, CodingKey {
        case status
        case exitStatus = "exitstatus"
    }

    var isRunning: Bool { status == "running" }
    var succeeded: Bool { exitStatus?.hasPrefix("OK") == true }
}

enum ProxmoxTaskOutcome: Equatable {
    case succeeded
    case failed
}
