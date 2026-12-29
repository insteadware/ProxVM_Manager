import Foundation

/// Desktop events after which an open Proxmox session must not stay open.
public enum SessionEndReason: Sendable {
    case sleep
    case screenLock
    case userSwitch

    var notice: String {
        switch self {
        case .sleep:
            #if os(macOS)
            return "The session was cleared because this Mac went to sleep."
            #else
            return "The session was cleared because this computer went to sleep."
            #endif
        case .screenLock:
            return "The session was cleared because the screen was locked."
        case .userSwitch:
            return "The session was cleared because another user was switched to."
        }
    }
}

@MainActor
public protocol SessionEndMonitoring: AnyObject {
    /// `onEnd` returns once the session is closed, so an implementation can
    /// hold back sleep until then.
    func start(onEnd: @escaping @MainActor (SessionEndReason) async -> Void)
}
