import AppKit
import SwiftUI

struct ConnectionView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focusedField: Field?

    private enum Field {
        case displayName, host, port, username, password
    }

    var body: some View {
        HStack(spacing: 0) {
            introduction
                .frame(width: 330)
                .frame(maxHeight: .infinity)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.055, green: 0.105, blue: 0.13), Color(red: 0.07, green: 0.18, blue: 0.19)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            connectionForm
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .onAppear {
            focusedField = model.settings.host.isEmpty ? .host : .password
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                Text("ProxVM\nManager")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
            }

            Spacer()

            VStack(alignment: .leading, spacing: 14) {
                Text("Direct control.\nNothing extra.")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .tracking(-0.6)
                Text("Manage your QEMU virtual machines over the Proxmox API, directly from this Mac to your server.")
                    .font(.body)
                    .foregroundStyle(Color.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                FeatureLine(icon: "lock.shield", text: "Password used once per connection")
                FeatureLine(icon: "memorychip", text: "Session credentials held in memory")
                FeatureLine(icon: "externaldrive.badge.wifi", text: "No cloud relay or telemetry")
            }

            Spacer()

            Text("Independent software. Not affiliated with Proxmox Server Solutions GmbH.")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.55))
        }
        .padding(32)
    }

    private var connectionForm: some View {
        @Bindable var model = model
        return VStack {
            Spacer(minLength: 24)

            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Connect to Proxmox")
                        .font(.largeTitle.weight(.semibold))
                        .tracking(-0.5)
                    Text("Your password is required each time you connect and is never saved.")
                        .foregroundStyle(.secondary)
                }

                if let notice = model.noticeMessage {
                    Label(notice, systemImage: "lock.open.trianglebadge.exclamationmark")
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 16) {
                    GridRow {
                        Text("Display name")
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        TextField("Optional", text: $model.settings.displayName)
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .displayName)
                    }
                    GridRow {
                        Text("Host")
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("pve.example.com or 192.0.2.10", text: $model.settings.host)
                                .textFieldStyle(.roundedBorder)
                                .focused($focusedField, equals: .host)
                            TextField("8006", value: $model.settings.port, format: .number.grouping(.never))
                                .textFieldStyle(.roundedBorder)
                                .labelsHidden()
                                .frame(width: 76)
                                .focused($focusedField, equals: .port)
                        }
                    }
                    GridRow {
                        Text("Username")
                            .foregroundStyle(.secondary)
                        TextField("user@pve", text: $model.settings.username)
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .username)
                    }
                    GridRow {
                        Text("Password")
                            .foregroundStyle(.secondary)
                        SecureField("Required for this session", text: $model.password)
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .password)
                            .onSubmit(connect)
                    }
                }
                .disabled(model.phase == .connecting)

                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "checkmark.shield")
                        .foregroundStyle(.green)
                    Text("Only the display name, host, port, username, and any certificate you approve are remembered. Open Settings for security details.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    if model.phase == .connecting {
                        Button("Cancel") {
                            Task { await model.disconnect() }
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                    if model.phase == .disconnected {
                        Button {
                            model.prepareHostSSH(host: model.settings.host)
                        } label: {
                            Label("Host SSH", systemImage: "terminal")
                        }
                        .disabled(model.settings.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Open an SSH session to this host without logging in to the Proxmox API")
                    }
                    Spacer()
                    if model.phase == .connecting {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.trailing, 4)
                    }
                    Button {
                        connect()
                    } label: {
                        Text(model.phase == .connecting ? "Connecting…" : "Connect Securely")
                            .frame(minWidth: 128)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.phase == .connecting)
                }
            }
            .frame(width: 430)
            .padding(.horizontal, 32)

            Spacer(minLength: 24)
        }
    }

    private func connect() {
        guard model.phase != .connecting else { return }
        focusedField = nil
        Task { await model.connect() }
    }
}

private struct FeatureLine: View {
    let icon: String
    let text: String

    var body: some View {
        Label(text, systemImage: icon)
            .font(.callout)
            .foregroundStyle(Color.white.opacity(0.82))
            .labelStyle(.titleAndIcon)
    }
}
