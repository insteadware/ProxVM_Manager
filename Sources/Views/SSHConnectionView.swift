import SwiftUI

struct SSHConnectionView: View {
    @Environment(AppModel.self) private var model
    let initialDraft: SSHConnectionDraft

    private var draft: SSHConnectionDraft {
        model.sshDraft ?? initialDraft
    }

    private var host: Binding<String> {
        Binding(
            get: { model.sshDraft?.host ?? initialDraft.host },
            set: { model.sshDraft?.host = $0 }
        )
    }

    private var username: Binding<String> {
        Binding(
            get: { model.sshDraft?.username ?? "" },
            set: { model.sshDraft?.username = $0 }
        )
    }

    private var port: Binding<Int> {
        Binding(
            get: { model.sshDraft?.port ?? 22 },
            set: { model.sshDraft?.port = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Open SSH in Terminal")
                        .font(.title2.weight(.semibold))
                    Text(draft.title)
                        .foregroundStyle(.secondary)
                }
            }

            Text("The app creates a validated ssh:// destination and hands it to macOS Terminal. Terminal and the system SSH client handle host keys, passwords, private keys, and agents; none of those secrets enter this app.")
                .fixedSize(horizontal: false, vertical: true)

            Label("SSH is separate from your Proxmox login. You get the access of the SSH account you enter, whatever your Proxmox account may do. If this Mac has an SSH key the server trusts, there is no password prompt.", systemImage: "person.badge.key")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 16) {
                GridRow {
                    Text("Host or IP")
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    TextField("server.example.com or 192.0.2.20", text: host)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("SSH username")
                        .foregroundStyle(.secondary)
                    TextField("admin", text: username)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("SSH port")
                        .foregroundStyle(.secondary)
                    TextField("22", value: port, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                }
            }

            if draft.discoveryInProgress {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Asking the QEMU guest agent for IP addresses…")
                        .foregroundStyle(.secondary)
                }
            }

            if !draft.discoveredAddresses.isEmpty {
                HStack(spacing: 10) {
                    Menu("Use a Reported Address") {
                        ForEach(draft.discoveredAddresses, id: \.self) { address in
                            Button(address) { host.wrappedValue = address }
                        }
                    }
                    .fixedSize()
                    Text("Reported by the guest itself and not verified. Check that it is the machine you expect.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let message = draft.discoveryMessage {
                Label(message, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Label("SSH fields are not saved. Terminal windows remain independent if you disconnect or quit this app.", systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel") { model.cancelSSH() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isOpeningTerminal)
                Spacer()
                if model.isOpeningTerminal {
                    ProgressView().controlSize(.small)
                }
                Button("Open in Terminal") {
                    Task { await model.openSSH() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(model.isOpeningTerminal || draft.host.isEmpty || draft.username.isEmpty)
            }
        }
        .padding(26)
        .frame(width: 590)
        .interactiveDismissDisabled(model.isOpeningTerminal)
        .onDisappear {
            model.cancelSSH(draftID: initialDraft.id)
        }
    }
}
