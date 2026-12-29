import SwiftUI

struct SecuritySettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var didForget = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Security & Privacy", systemImage: "lock.shield")
                        .font(.title2.weight(.semibold))
                    Text("A local, direct connection between this Mac and your Proxmox VE server.")
                        .foregroundStyle(.secondary)
                }

                GroupBox("Data retained between launches") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Only the optional display name, host or IP address, HTTPS port, and username are saved in app preferences after a successful login. If you approve a certificate macOS does not trust, its SHA-256 fingerprint is saved with the host and port.")
                        Text("Passwords, Proxmox tickets, CSRF tokens, API-token secrets, VM inventory, and logs are not saved.")
                            .fontWeight(.medium)
                        HStack(spacing: 10) {
                            // Always available: there may be a new approval to undo.
                            Button("Forget Saved Connection and Certificates") {
                                model.forgetSavedMetadata()
                                didForget = true
                            }
                            .disabled(model.phase == .connecting)
                            if didForget {
                                Label("Removed", systemImage: "checkmark")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onChange(of: model.phase) { didForget = false }
                        .onAppear { didForget = false }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox("Password and session lifetime") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("The password is entered for each connection and used only to request a Proxmox session ticket. The app clears its password binding when an attempt starts.")
                        Text("The ticket and CSRF token remain in memory for the active session. Disconnecting, quitting, screen lock, Mac sleep, or switching to another user drops the session. Proxmox may expire or revoke it earlier.")
                        Text("Native text fields, Foundation, TLS, and Proxmox can create framework-owned copies. The app does not claim guaranteed erasure of every transient memory copy.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox("SSH in macOS Terminal") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Host and guest SSH actions hand only a validated ssh:// destination to macOS Terminal. This app does not run shell commands, AppleScript, or temporary command scripts.")
                        Text("Terminal and the system SSH client own host-key verification, passwords, private keys, and agents. SSH passwords and private keys never enter this app.")
                            .fontWeight(.medium)
                        Text("For running guests, the app can ask the QEMU guest agent for literal IP addresses. If discovery is unavailable or disabled, enter the guest hostname or IP manually. SSH drafts are session-only and are never saved.")
                        Text("Terminal windows remain independent if you disconnect or quit this app.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox("Server identity and network access") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Normal macOS certificate validation is always tried first. If it fails, verify the displayed SHA-256 certificate fingerprint independently before trusting it. The app then accepts only that exact certificate for that host and port, and warns you if it changes.")
                        Text("Redirects, URL caching, stored cookies, credential storage, telemetry, analytics, and third-party SDKs are disabled or absent.")
                        Link("Read the official Proxmox VE API documentation", destination: URL(string: "https://pve.proxmox.com/wiki/Proxmox_VE_API")!)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox("Recommended Proxmox permissions") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Use a dedicated, non-root account. Grant access only to the VM paths this app should manage, with read permission and VM.PowerMgmt for lifecycle actions. Limit privileges elsewhere.")
                        Text("To see host and storage usage, add the read-only Sys.Audit permission for the host and Datastore.Audit for its storage. The built-in PVEAuditor role includes both.")
                        Text("Accounts that require an additional login factor are not supported by this first version. No attempt is made to bypass that requirement.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                Text("ProxVM Manager \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"))\nIndependent software; not affiliated with Proxmox Server Solutions GmbH.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(26)
        }
        .frame(width: 620, height: 650)
    }
}
