# Security, Architecture, and Roadmap

This document describes the source currently checked into this repository. It separates behavior present in the source from follow-up work so the document does not imply that planned protections are already implemented.

## Project goals

ProxVM Manager is a local client for routine QEMU VM inventory and lifecycle actions. It uses the Proxmox VE HTTPS API for management. The macOS app delegates interactive SSH sessions to macOS Terminal and OpenSSH. The Linux app does not offer SSH yet.

The intended security posture is least privilege, direct encrypted connections, no application-side storage of passwords or SSH keys, and clear user approval when a server certificate cannot be validated normally.

## Architecture and code ownership

| Area | Location | Responsibility |
| --- | --- | --- |
| App state | `Sources/App` | Connection lifecycle, inventory refresh, selected VM, actions, and transient SSH/trust prompts. |
| Data models | `Sources/Models` | Connection settings, VM/task representations, actions, and validated SSH destinations. |
| Proxmox networking | `Sources/Networking/ProxmoxAPIClient.swift` | HTTPS API requests, login ticket/CSRF handling, inventory, VM lifecycle calls, and guest-agent requests. |
| Certificate decision | `Sources/Networking/CertificatePolicy.swift` | Shared. Accepts only the approved fingerprint once system validation has failed, and records what was refused. |
| HTTPS client interface | `Sources/Networking/HTTPTransport.swift` | Shared. The rules every platform's HTTPS client must follow. |
| HTTPS on macOS | `Sources/macOS/URLSessionTransport.swift`, `ServerTrustDelegate.swift` | URLSession, system TLS validation, fingerprint calculation, and redirect refusal. |
| HTTPS on Linux | `Sources/Linux/LinuxPlatform/SoupTransport.swift` | The same with libsoup 3 and GLib's TLS. |
| SSH handoff | `Sources/macOS/TerminalHandoff.swift` | macOS only. Opens a validated `ssh://` URL in macOS Terminal. |
| Preferences | `Sources/Persistence`, `Sources/Linux/LinuxPlatform/PrivateFilePreferences.swift` | Saves non-secret Proxmox connection metadata and approved certificate fingerprints, in `UserDefaults` on macOS and a private file on Linux. |
| Sleep and lock | `Sources/macOS/MacSessionEndMonitor.swift`, `Sources/Linux/LinuxPlatform/LinuxSessionEndMonitor.swift` | Ends the session before sleep and on screen lock. |
| UI | `Sources/Views`, `Sources/Linux/App` | SwiftUI screens on macOS, GTK 4 and libadwaita on Linux. |
| Tests | `Tests` | Shared tests, `Tests/macOS` for URLSession trust, and `Tests/Linux` for the real HTTPS client, settings file, and D-Bus signals. |
| App configuration | `Config` | Bundle metadata and App Sandbox/network-client entitlements. |

## Data and credential handling

| Data | Current handling |
| --- | --- |
| Proxmox password | Entered for each login attempt. The SecureField binding is cleared when connection begins. The password is sent only in the HTTPS ticket request; framework-owned transient copies cannot be guaranteed erased. |
| Proxmox ticket and CSRF token | Kept in the `ProxmoxAPIClient` actor in memory for the active API session. On macOS the URL session is ephemeral and disables URL cache, credential storage, cookie storage, and automatic cookie handling. On Linux the libsoup session has no cookie jar, cache, logger, or authentication manager. Disconnect closes every connection. The Linux app also turns off core dumps and Swift's crash report, so a crash does not write its memory to disk or to the system log, and keeps other programs of the same user from reading its memory. |
| Saved Proxmox settings | Display name, host, port, and username are saved after a successful connection: in app preferences on macOS, and in `$XDG_CONFIG_HOME/proxvm-manager/settings.json` (by default under `~/.config`) on Linux, in a folder and file only the user can read. The Linux app ignores a settings file that belongs to another user. These are not authentication secrets. Both apps offer a forget action. |
| SSH host, username, and port | Drafted in memory for the current SSH sheet only. This version does not offer opt-in persistence for SSH host/user metadata. |
| SSH passwords and keys | Never entered into or saved by this app. Terminal/OpenSSH handles password prompts, user keys, agents, and host-key decisions. |
| Guest-agent addresses | Read from the Proxmox API when the guest is running and the agent is available. The response is treated as untrusted and filtered to literal IP addresses with a bounded result count. Manual entry is available. |
| Certificate approval | The approved leaf-certificate SHA-256 fingerprint is saved in the same place for that exact host and port. A fingerprint is public, not a secret. The forget action removes it. |
| Inventory and logs | VM inventory and host and storage usage are held in memory, and cleared when the session ends. The app has no telemetry or analytics implementation and does not persist API response bodies or application logs. |

## Network and server identity

- The configured Proxmox endpoint is always constructed as HTTPS. Both HTTPS clients require TLS 1.2 or newer.
- Normal system certificate-chain and hostname evaluation is attempted first.
- If evaluation fails, the user sees the endpoint, validation issues, and leaf-certificate SHA-256 fingerprint. The user must affirm that they independently checked that exact fingerprint before the trust action is enabled.
- An unapproved certificate is refused immediately, before any request or password is sent. The app asks the user with no connection open, so no network timeout limits the check, then connects again accepting only the approved fingerprint.
- If a server with an approved certificate later presents a different one that the system does not trust, the user sees a distinct "certificate has changed" warning with both fingerprints. If this happens during a session, the session is cleared.
- An approved exception is scoped to the host, port, and fingerprint. It never applies to an HTTPS proxy. This explicit exception can override any trust failure, including expiry or name mismatch; users should not approve until the fingerprint is verified from an independent trusted source.
- HTTP redirects are refused to avoid forwarding authentication data to another origin.
- A response over 16 MB, or an inventory of more than 10,000 entries, is discarded, so a server cannot use up the computer's memory. The Linux app shows at most 500 virtual machines.
- Requests disable local URL caching, and neither client stores cookies or credentials.

On Linux:

- GLib's TLS code normally skips the certificate check when it resumes an earlier TLS session, so a certificate could be accepted after its approval was removed. The app turns resumption off.
- The TLS minimum otherwise depends on the system's GnuTLS configuration and environment. The app checks the TLS version and the certificate again after every handshake and closes the connection before sending anything if either is not acceptable.
- The app connects directly and ignores proxy settings, so an approval can never apply to a proxy.

The certificate prompt protects against silently accepting an unknown certificate, but it cannot protect a user who approves an attacker-controlled fingerprint without checking it independently. Installing the Proxmox cluster CA in the macOS trust store is preferable for managed systems.

Two limits are deliberate. A certificate that the system trusts is accepted even if a different one was approved before, so a root CA installed on the computer, such as one used for corporate TLS inspection, is not detected. The approved fingerprints are in an ordinary preferences file, so software that can already modify the user's files could change them. On macOS the app reads only its own preferences file, so launch arguments cannot add an approval.

## Sleep and screen lock

macOS announces both to the app, and the session is closed. The same happens when another user is switched to. Before sleep, macOS does not wait for this to finish, so it may complete on waking. On Linux the app listens for logind's `PrepareForSleep` and holds sleep back until the session is closed, up to logind's own time limit. It treats logind's `Lock` signal and `LockedHint`, and the `ActiveChanged` signal of the freedesktop, GNOME, Cinnamon, MATE, and Xfce screen savers, as a lock. It also ends the session when another user is switched to. A password that was typed but not sent is cleared as well. A screen saver that starts without locking therefore ends the session too.

A screen locker that announces none of these, such as `swaylock` started on its own, cannot be detected. The connection screen shows a warning when no known screen saver service is running, or when sleep cannot be held back. The signals are tested with a stand-in for logind, not yet on a real desktop.

## SSH boundary

This section applies to macOS. SSH is independent of the Proxmox login: it has the access of the SSH account the user enters, and the user's SSH keys may make it work without a password. The SSH sheet says so. The app validates host/IP, username, and port, builds an `ssh://` URL with `URLComponents`, and asks `NSWorkspace` to open it in Terminal. It does not interpolate a shell command, run AppleScript, create a temporary script, or implement the SSH protocol. OpenSSH owns authentication and host-key verification. SSH fields are currently session-only; adding an opt-in to save only host, username, and port is a product follow-up, not current behavior.

The guest-agent response is input from inside a managed guest, so its addresses must be plain literal IPs, without zone suffixes, and are never accepted as hostnames or shell text. They are offered as unverified suggestions and not filled in, because a guest could name another machine. If guest-agent discovery fails or returns no usable address, the user can enter an address manually.

## Permissions and sandbox

The macOS app enables the App Sandbox and only the outbound network-client entitlement. The Linux app is not sandboxed yet; it runs with the user's normal permissions. Use a dedicated, non-root Proxmox account. Grant read access and `VM.PowerMgmt` only for the VM paths the user intends to manage. Host and storage usage come from the same inventory request, and need the read-only `Sys.Audit` permission on the host and `Datastore.Audit` on the storage. Without `Sys.Audit`, Proxmox lists the host without numbers and the app says so. Verify any broader cluster-level permission needed for the inventory endpoint against the installed Proxmox version. Multi-factor login is not implemented and is not bypassed.

The project currently uses an ad hoc signing identity. That is suitable for local development, not frictionless distribution. A distributable release should use Developer ID signing and Apple notarization, with a documented and verifiable update path.

## Known issues

1. **No optional SSH metadata persistence.** Host, username, and port are not saved. If persistence is added, it should be opt-in and must never include an SSH password, private key, passphrase, or agent secret.
2. **Cancellation diagnostics are broad.** Several cancellation paths are presented as the generic message “The request was cancelled.” Improve classification of explicit user cancellation, task cancellation, TLS challenge rejection, and transport failure without logging credentials, tickets, CSRF tokens, or full sensitive responses.

## Roadmap

### Diagnostics and SSH

- Add optional, clearly labeled saving of SSH host, username, and port. Default to off; do not persist SSH authentication secrets.
- Present actionable login failures while retaining enough non-secret context to distinguish bad credentials, unsupported second-factor flow, certificate rejection, cancellation, timeout, and Proxmox permission errors.
- Add tests for preference clearing of any newly saved SSH metadata.

### Linux

- Confirm login, the certificate prompt, screen lock, and sleep on a real Linux desktop with a real Proxmox server.
- Add SSH and guest address discovery.
- Package the app, preferably as a sandboxed Flatpak.

### Release hardening

- Replace ad hoc signing with a Developer ID signing and notarization workflow.
- Document supported Proxmox versions and validate least-privilege ACL guidance against them.
- Keep dependency, telemetry, and permission changes explicit in review. The current project has no third-party packages.
- Review all UI and error text whenever credential retention, TLS trust, or SSH behavior changes.

## Verification checklist for a release

- Build the Release scheme from the exact commit being tagged.
- Run the unit test suite in Xcode and with `swift test` on Linux, including API, persistence, SSH, trust, and selection regression cases.
- Confirm no secrets, private keys, real credentials, or real host inventory are included in source or test fixtures.
- Inspect the app entitlements and code signature, and confirm `get-task-allow` is absent; verify the DMG and its checksum.
- Test on a clean macOS user account with a normal trusted certificate and with a self-signed Proxmox certificate after independent fingerprint verification. Reconnect to confirm there is no second prompt, then replace the server certificate and confirm the change warning.
- Test SSH host and guest handoff in Terminal, including unknown/changed OpenSSH host-key prompts.
