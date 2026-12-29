# ProxVM Manager

A native app for viewing and controlling QEMU virtual machines on a Proxmox® VE server. There is a macOS app and a Linux app. Both connect directly to the configured Proxmox HTTPS API and do not use a cloud relay. They share one Swift core.

Independent software, not affiliated with Proxmox Server Solutions GmbH.

![The macOS app showing two hosts, their storage, and a list of virtual machines](docs/images/macos-virtual-machines.png)

| Connecting on macOS | On Linux |
| --- | --- |
| <img src="docs/images/macos-connect.png" alt="The macOS connection screen with fields for host, username, and password" width="520"> | <img src="docs/images/linux-virtual-machines.png" alt="The Linux app showing hosts, storage, and virtual machines, each with an Actions menu" width="320"> |

The servers and virtual machines shown are made up.

## Install on macOS

Requires macOS 14 or later, on Apple silicon or Intel. For Linux, [build from source](#build-and-run-on-linux).

1. Download the `.dmg` file from the [latest release](../../releases/latest) and open it.
2. Drag **ProxVM Manager** to Applications.
3. Open it. macOS may block it the first time, because this build is not notarized by Apple. Close that message, open **System Settings → Privacy & Security**, scroll down to the message about the app, and click **Open Anyway**.

To check the download, compare the output of `shasum -a 256` on the file with the `.sha256` file in the release.

Found a problem? Please [open an issue](../../issues). Do not include passwords, tickets, or details of your server.

## Features on macOS

- View QEMU VM status and basic resource information.
- See CPU, memory, and system disk usage for each Proxmox host, and how full each storage is.
- Start, shut down, reboot, and force stop VMs. Every action asks for confirmation first.
- Open SSH sessions to the Proxmox host or a guest in macOS Terminal. SSH is separate from the Proxmox login and has the access of the SSH account you enter.
- Discover guest addresses through the QEMU guest agent when available, with manual entry as a fallback.
- Require an explicit fingerprint verification confirmation before accepting an untrusted Proxmox API certificate, remember that exact certificate, and warn if it changes.

## Features on Linux

- Connect with host, port, username, and password.
- The same certificate prompt, remembered approval, and change warning as on macOS.
- List QEMU VMs with their status, and show the same host and storage usage as on macOS. Both refresh every 10 seconds, or with **Refresh**.
- Start, shut down, reboot, and force stop VMs from the **Actions** menu, with a confirmation first.
- End the session with **Disconnect**, and automatically on screen lock and before sleep where the desktop announces them.

Not in the Linux version yet: SSH, guest address discovery, and packages to install.

## Requirements on macOS

- macOS 14 or later.
- Xcode with the macOS SDK.
- A Proxmox VE account with only the permissions needed for the VMs this app should manage.

The macOS app uses only Apple system frameworks. Neither app uses third-party Swift packages.

## Build on macOS

Open `ProxVMManager.xcodeproj` in Xcode and build the `ProxVMManager` scheme, or use:

```sh
xcodebuild \
  -project ProxVMManager.xcodeproj \
  -scheme ProxVMManager \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  build
```

Release builds turn off `CODE_SIGN_INJECT_BASE_ENTITLEMENTS`, so Xcode does not add the `com.apple.security.get-task-allow` entitlement that would let other processes attach a debugger and read the app's memory. Instruments therefore cannot attach to a Release build; profile a Debug build instead. Check a build before using or sharing it; the output must not contain `get-task-allow`:

```sh
codesign -d --entitlements - "path/to/ProxVM Manager.app"
```

## Build and run on Linux

Developed and tested with Swift 6.4.4 on Ubuntu 24.04 (arm64). Install Swift from [swift.org](https://www.swift.org/install/linux/), then the system libraries:

```sh
sudo apt install libadwaita-1-dev libsoup-3.0-dev glib-networking ca-certificates
```

Build and start the app from the repository folder:

```sh
swift run -c release proxvm-manager
```

Run the tests, which also need `openssl`, `python3`, and `dbus-daemon`:

```sh
swift test
```

The Linux tests include the real HTTPS client against a local server with throwaway certificates. They never contact a Proxmox server.

## First connection

Enter the Proxmox host, port, Proxmox username (including its realm, such as `user@pve`), and password. The password is used for that login attempt and is not saved. If the system cannot validate the server certificate, compare its displayed SHA-256 fingerprint with the output of `pvenode cert info` on the server's console before approving it. The approved fingerprint is saved for that host and port, and the app shows a prominent warning if the server later presents a different untrusted certificate. **Settings → Forget Saved Connection and Certificates** removes it on macOS, and the button of the same name below the connection form does on Linux.

On macOS, SSH fields are currently session-only. Terminal and OpenSSH handle SSH passwords, keys, agents, and host-key prompts; the app does not receive or store those SSH secrets.

## Security and permissions

Use a dedicated, non-root Proxmox account and grant access only to the VM paths and actions required. The app uses the Proxmox API over HTTPS and recommends VM read access plus `VM.PowerMgmt` for lifecycle actions. Host usage also needs the read-only `Sys.Audit` permission on the host, and storage usage needs `Datastore.Audit` on the storage. Without them the apps still work and leave those numbers out. Accounts requiring a second authentication factor are not supported by this version.

See [Security, Architecture, and Roadmap](docs/SECURITY-ARCHITECTURE-ROADMAP.md) for credential handling, certificate trust, SSH handoff, known limitations, and planned work.

## Project layout

- `Sources/App` — shared application state, and the macOS entry point.
- `Sources/Models` — connection, VM, task, and SSH data models.
- `Sources/Networking` — shared Proxmox API client, certificate policy, and the interface to each platform's HTTPS client.
- `Sources/Persistence` — non-secret connection preferences.
- `Sources/Views` — SwiftUI screens for macOS.
- `Sources/macOS` — URLSession, certificate checks, sleep and lock detection, and Terminal handoff for macOS.
- `Sources/Linux` — the GTK 4 and libadwaita app, and the libsoup HTTPS client, settings file, and sleep and lock detection for Linux.
- `Tests` — shared tests, with platform-specific ones in `Tests/macOS` and `Tests/Linux`.
- `Package.swift` — builds the shared core, its tests, and the Linux app. The macOS app is built by the Xcode project from the same files.
- `Config` — app metadata and sandbox entitlements.

## Development note

**Built with AI (Claude).** Review and test the app yourself before relying on it, especially before giving it access to a Proxmox VE environment. The Linux version has been tested in a container with simulated lock and sleep signals, not yet on a physical desktop.

## License and trademarks

The source code is available under the [MIT License](LICENSE), without warranty.

The Linux app uses the system's own GTK 4, libadwaita, libsoup 3, and GLib libraries. They are separate projects under the LGPL and are not included here.

This is an independent project. It is not affiliated with, endorsed by, or sponsored by Proxmox Server Solutions GmbH. Proxmox® is a registered trademark of Proxmox Server Solutions GmbH in the EU, the U.S., and other countries. Other product names belong to their owners.
