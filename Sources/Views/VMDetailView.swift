import SwiftUI

struct VMDetailView: View {
    @Environment(AppModel.self) private var model
    let vm: VirtualMachine

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(vm.isRunning ? Color.green : Color.secondary)
                            .frame(width: 8, height: 8)
                        Text(vm.name)
                            .font(.headline)
                        Text("VM \(vm.vmid)")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if !vm.tags.isEmpty {
                        Text(vm.tags.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                actionButtons
            }

            HStack(spacing: 24) {
                Metric(label: "Node", value: vm.node)
                Metric(label: "vCPUs", value: vm.cpuCount.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "—")
                Metric(label: "Memory", value: bytePair(vm.memoryUsed, vm.memoryTotal))
                Metric(label: "Root disk", value: bytePair(vm.rootDiskUsed, vm.rootDiskTotal))
                Metric(label: "State", value: vm.status.capitalized)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    }

    @ViewBuilder
    private var actionButtons: some View {
        if model.runningActions.contains(vm.id) {
            ProgressView()
                .controlSize(.small)
                .padding(.trailing, 6)
        }
        Button {
            model.prepareGuestSSH(for: vm)
        } label: {
            Label("SSH", systemImage: "terminal")
        }
        .help("Open an SSH session to this guest in Terminal")

        ForEach(VMAction.allCases) { action in
            Button {
                model.request(action, for: vm)
            } label: {
                Label(action.title, systemImage: action.systemImage)
            }
            .disabled(!action.isAvailable(vm) || model.runningActions.contains(vm.id))
            .help(action == .stop ? "Immediately cut power to this VM; data loss is possible" : action.title)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func bytePair(_ used: Int64?, _ total: Int64?) -> String {
        guard let used, let total, total > 0 else { return "—" }
        return "\(ByteFormatter.short(used)) / \(ByteFormatter.short(total))"
    }
}

private struct Metric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
