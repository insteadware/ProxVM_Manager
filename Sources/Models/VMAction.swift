import Foundation

public enum VMAction: String, CaseIterable, Identifiable {
    case start
    case shutdown
    case reboot
    case stop

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .start: return "Start"
        case .shutdown: return "Shut Down"
        case .reboot: return "Reboot"
        case .stop: return "Force Stop"
        }
    }

    var systemImage: String {
        switch self {
        case .start: return "play.fill"
        case .shutdown: return "power"
        case .reboot: return "arrow.clockwise"
        case .stop: return "stop.fill"
        }
    }

    var endpointComponent: String { rawValue }

    public var isAvailable: (VirtualMachine) -> Bool {
        switch self {
        case .start:
            return { $0.isStopped }
        case .shutdown, .reboot, .stop:
            return { $0.isRunning }
        }
    }

    public func confirmationMessage(for vm: VirtualMachine) -> String {
        switch self {
        case .start:
            return "Start \(vm.name) (VM \(vm.vmid))?"
        case .shutdown:
            return "Request a graceful shutdown of \(vm.name) (VM \(vm.vmid))? The guest operating system must cooperate."
        case .reboot:
            return "Request a reboot of \(vm.name) (VM \(vm.vmid))? Unsaved work in the guest may be lost."
        case .stop:
            return "Immediately stop \(vm.name) (VM \(vm.vmid))? This is equivalent to removing power and can corrupt guest data."
        }
    }
}

public struct VMActionRequest: Identifiable, Equatable {
    public let vm: VirtualMachine
    public let action: VMAction
    public var id: String { "\(vm.id)/\(action.rawValue)" }
}
