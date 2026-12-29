import Foundation

public enum ProxmoxAPIError: LocalizedError, Equatable {
    case authenticationFailed
    case twoFactorRequired
    case sessionExpired
    case certificateRejected
    case certificateUntrusted(TrustChallenge)
    case secureConnectionFailed
    case unreachable
    case permissionDenied
    case resourceNotFound
    case requestRejected
    case serverError(Int)
    case invalidResponse
    case malformedResponse
    case responseTooLarge
    case taskFailed
    case taskOutcomeUnconfirmed
    case cancelled

    /// Errors after which the current session must not be used any further.
    var endsSession: Bool {
        switch self {
        case .sessionExpired, .certificateUntrusted:
            return true
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .authenticationFailed:
            return "Proxmox rejected the username or password. Nothing was connected."
        case .twoFactorRequired:
            return "This account requires an additional authentication factor. This first version does not support that login flow."
        case .sessionExpired:
            return "The Proxmox session expired or was revoked. Connect again with your password."
        case .certificateRejected:
            return "The server certificate was not trusted. No connection was made."
        case .certificateUntrusted:
            return "The server presented a certificate you have not approved, so the connection was closed. Connect again to review it."
        case .secureConnectionFailed:
            return "A secure TLS connection could not be established. Check the server certificate and TLS configuration."
        case .unreachable:
            #if os(macOS)
            return "The Proxmox server could not be reached. Check the host, port, network connection, and macOS Local Network permission."
            #else
            return "The Proxmox server could not be reached. Check the host, port, and network connection."
            #endif
        case .permissionDenied:
            return "Proxmox denied this action. The account needs VM.PowerMgmt and permission to view these virtual machines."
        case .resourceNotFound:
            return "Proxmox could not find that resource. It may have moved or been removed; refresh the inventory."
        case .requestRejected:
            return "Proxmox rejected the request. Refresh the VM state and try again."
        case .serverError(let status):
            return "Proxmox returned a server error (HTTP \(status)). No server response details were retained."
        case .invalidResponse:
            return "The server returned a non-HTTPS API response. Check that this is a Proxmox VE endpoint."
        case .malformedResponse:
            return "The Proxmox response could not be decoded. Check that the server runs a compatible Proxmox VE version."
        case .responseTooLarge:
            return "The server sent far more data than expected, so the answer was discarded."
        case .taskFailed:
            return "Proxmox reported that the task failed. Review the task in Proxmox before retrying."
        case .taskOutcomeUnconfirmed:
            return "The action was submitted, but its outcome was not confirmed within two minutes. Check Proxmox task history before retrying; the task may still be running."
        case .cancelled:
            return "The request was cancelled."
        }
    }
}
