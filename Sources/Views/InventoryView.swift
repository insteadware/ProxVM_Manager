import SwiftUI

struct InventoryView: View {
    @Environment(AppModel.self) private var model
    @State private var searchText = ""
    @State private var showRunningOnly = false
    @State private var sortOrder = [KeyPathComparator(\VirtualMachine.name)]

    private var visibleVMs: [VirtualMachine] {
        model.virtualMachines
            .filter { vm in
                (!showRunningOnly || vm.isRunning) &&
                (searchText.isEmpty ||
                 vm.name.localizedCaseInsensitiveContains(searchText) ||
                 String(vm.vmid).contains(searchText) ||
                 vm.node.localizedCaseInsensitiveContains(searchText) ||
                 vm.tags.contains(where: { $0.localizedCaseInsensitiveContains(searchText) }))
            }
            .sorted(using: sortOrder)
    }

    private var selectedVM: VirtualMachine? {
        guard let id = model.selectedVMID else { return nil }
        return model.virtualMachines.first(where: { $0.id == id })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            summary
            Divider()
            if !model.hosts.isEmpty || !model.storages.isEmpty {
                HostUsageView()
                Divider()
            }
            table
            if let selectedVM {
                Divider()
                VMDetailView(vm: selectedVM)
            }
            Divider()
            footer
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Name, VMID, node, or tag")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $showRunningOnly) {
                    Label("Running Only", systemImage: "line.3.horizontal.decrease.circle")
                }
                .toggleStyle(.button)
                .help("Show only running virtual machines")

                Button {
                    model.prepareHostSSH()
                } label: {
                    Label("Host SSH", systemImage: "terminal")
                }
                .help("Open an SSH session to the Proxmox host in Terminal")

                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(model.isRefreshing)
                .help("Refresh virtual machine inventory (⌘R)")

                Button {
                    Task { await model.disconnect() }
                } label: {
                    Label("Disconnect", systemImage: "lock.fill")
                }
                .help("Disconnect and erase the in-memory session (⇧⌘D)")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.activeEndpoint?.displayLabel ?? "Proxmox")
                    .font(.title2.weight(.semibold))
                Text(model.activeEndpoint?.networkLabel ?? "")
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label("Session Active", systemImage: "lock.shield.fill")
                .font(.callout.weight(.medium))
                .foregroundStyle(.green)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private var summary: some View {
        HStack(spacing: 0) {
            SummaryItem(
                value: model.virtualMachines.count,
                label: "Virtual Machines",
                icon: "server.rack",
                tint: .accentColor
            )
            SummaryItem(
                value: model.virtualMachines.filter(\.isRunning).count,
                label: "Running",
                icon: "bolt.fill",
                tint: .green
            )
            SummaryItem(
                value: model.virtualMachines.filter { !$0.isRunning }.count,
                label: "Not Running",
                icon: "moon.fill",
                tint: .secondary
            )
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text("QEMU only")
                    .font(.callout.weight(.medium))
                Text("Templates and LXC containers are excluded")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private var table: some View {
        Table(visibleVMs, selection: Bindable(model).selectedVMID, sortOrder: $sortOrder) {
            TableColumn("Status", value: \.status) { vm in
                Label(vm.status.capitalized, systemImage: vm.isRunning ? "circle.fill" : "circle")
                    .foregroundStyle(vm.isRunning ? .green : .secondary)
                    .labelStyle(.iconOnly)
                    .help(vm.status.capitalized)
                    .frame(width: 24)
            }
            .width(42)
            TableColumn("Name", value: \.name) { vm in
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.name)
                        .fontWeight(vm.id == model.selectedVMID ? .semibold : .regular)
                    if let lock = vm.lock, !lock.isEmpty {
                        Text("Locked: \(lock)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .width(min: 170, ideal: 220, max: 320)
            TableColumn("VMID", value: \.vmid) { vm in
                Text(vm.vmid, format: .number.grouping(.never))
                    .monospacedDigit()
            }
            .width(70)
            TableColumn("Node", value: \.node)
                .width(min: 90, ideal: 120, max: 180)
            TableColumn("CPU") { vm in
                Text(vm.cpuUtilization.map { $0.formatted(.percent.precision(.fractionLength(1))) } ?? "—")
                    .monospacedDigit()
            }
            .width(76)
            TableColumn("Memory") { vm in
                Text(memoryText(for: vm))
                    .monospacedDigit()
            }
            .width(min: 90, ideal: 120)
            TableColumn("Uptime", value: \.uptime) { vm in
                Text(vm.uptime > 0 ? Duration.seconds(vm.uptime).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated)) : "—")
            }
            .width(110)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let vm = model.virtualMachines.first(where: { $0.id == id }) {
                Button("Open SSH in Terminal") { model.prepareGuestSSH(for: vm) }
                Divider()
                ForEach(VMAction.allCases) { action in
                    Button(action.title) { model.request(action, for: vm) }
                        .disabled(!action.isAvailable(vm))
                }
            }
        }
        .overlay {
            if visibleVMs.isEmpty {
                ContentUnavailableView {
                    Label(model.virtualMachines.isEmpty ? "No Virtual Machines Visible" : "No Matching Virtual Machines", systemImage: "server.rack")
                } description: {
                    Text(model.virtualMachines.isEmpty
                         ? "Check this account's VM permissions or create a QEMU virtual machine in Proxmox."
                         : "Change the search text or turn off Running Only.")
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let notice = model.noticeMessage {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Label("Automatic refresh every 10 seconds", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let lastRefresh = model.lastRefresh {
                Text("Updated \(lastRefresh, style: .relative)")
                    .foregroundStyle(.secondary)
            }
            if model.isRefreshing {
                ProgressView().controlSize(.small)
            }
        }
        .font(.caption)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private func memoryText(for vm: VirtualMachine) -> String {
        guard let used = vm.memoryUsed, let total = vm.memoryTotal, total > 0 else { return "—" }
        return "\(ByteFormatter.short(used)) / \(ByteFormatter.short(total))"
    }
}

private struct SummaryItem: View {
    let value: Int
    let label: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(value, format: .number)
                    .font(.title3.weight(.semibold).monospacedDigit())
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 175, alignment: .leading)
    }
}
