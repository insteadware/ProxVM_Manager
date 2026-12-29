import CLinuxDesktop
import Foundation
import ProxmoxCore

@MainActor
final class InventoryPage {
    /// Only what a row shows. CPU and memory change with every refresh, and
    /// rebuilding the rows for those would close an open Actions menu.
    private struct RowContent: Equatable {
        let id: String
        let name: String
        let subtitle: String
        let status: String
        let isRunning: Bool
        let actions: [VMAction]
        let isBusy: Bool
    }

    let widget: Widget

    /// Each row costs memory and time to build, so a list this long is cut off.
    private static let maximumRows = 500

    private let model: AppModel
    private let stack = gtk_stack_new()!
    private let list = gtk_list_box_new()!
    private let hostUsage = HostUsageSection()
    private let summary = makeLabel("", classes: ["dim-label"])
    private var shown: [RowContent] = []
    private let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    init(model: AppModel) {
        self.model = model
        HostUsageSection.installStyle()

        gtk_list_box_set_selection_mode(opaque(list), GTK_SELECTION_NONE)
        gtk_widget_add_css_class(list, "boxed-list")
        gtk_widget_set_valign(list, GTK_ALIGN_START)

        let empty = adw_status_page_new()!
        adw_status_page_set_icon_name(opaque(empty), "computer-symbolic")
        adw_status_page_set_title(opaque(empty), "No Virtual Machines Visible")
        adw_status_page_set_description(opaque(empty), "This account may need permission to view them in Proxmox.")

        gtk_stack_add_named(opaque(stack), empty, "empty")
        gtk_stack_add_named(opaque(stack), list, "list")

        let column = makeBox(GTK_ORIENTATION_VERTICAL, spacing: 12, [hostUsage.widget, summary, stack])
        setMargins(column, 24)
        let clamp = adw_clamp_new()!
        adw_clamp_set_maximum_size(opaque(clamp), 760)
        adw_clamp_set_child(opaque(clamp), column)
        widget = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(opaque(widget), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(opaque(widget), clamp)
    }

    func render() {
        hostUsage.show(hosts: model.hosts, storages: model.storages)

        let machines = model.virtualMachines.sorted { ($0.vmid, $0.node) < ($1.vmid, $1.node) }
        let running = machines.filter(\.isRunning).count
        var text = "\(machines.count) virtual \(machines.count == 1 ? "machine" : "machines"), \(running) running"
        if let lastRefresh = model.lastRefresh { text += " · Updated \(timeFormatter.string(from: lastRefresh))" }
        if machines.count > Self.maximumRows { text += " · Showing the first \(Self.maximumRows)" }
        gtk_label_set_text(opaque(summary), text)
        gtk_stack_set_visible_child_name(opaque(stack), machines.isEmpty ? "empty" : "list")

        let rows = machines.prefix(Self.maximumRows).map { content(for: $0) }
        guard rows != shown else { return }
        shown = rows
        gtk_list_box_remove_all(opaque(list))
        for content in rows { gtk_list_box_append(opaque(list), row(for: content)) }
    }

    private func content(for machine: VirtualMachine) -> RowContent {
        var status = machine.status.prefix(1).uppercased() + machine.status.dropFirst()
        if let lock = machine.lock, !lock.isEmpty { status += " (\(lock))" }
        return RowContent(
            id: machine.id,
            name: machine.name,
            subtitle: "VM \(machine.vmid) on \(machine.node)",
            status: status,
            isRunning: machine.isRunning,
            actions: VMAction.allCases.filter { $0.isAvailable(machine) },
            isBusy: model.runningActions.contains(machine.id)
        )
    }

    private func row(for content: RowContent) -> Widget {
        let row = adw_action_row_new()!
        // Names come from the server and must not be read as markup.
        adw_preferences_row_set_use_markup(cast(row), 0)
        adw_preferences_row_set_title(cast(row), content.name)
        adw_action_row_set_subtitle(cast(row), content.subtitle)

        let label = gtk_label_new(content.status)!
        gtk_widget_add_css_class(label, content.isRunning ? "success" : "dim-label")
        adw_action_row_add_suffix(cast(row), label)

        if content.isBusy {
            let spinner = gtk_spinner_new()!
            gtk_spinner_set_spinning(opaque(spinner), 1)
            gtk_widget_set_tooltip_text(spinner, "Waiting for Proxmox to finish")
            adw_action_row_add_suffix(cast(row), spinner)
        } else if !content.actions.isEmpty {
            adw_action_row_add_suffix(cast(row), actionsMenu(for: content))
        }
        return row
    }

    private func actionsMenu(for content: RowContent) -> Widget {
        let popover = gtk_popover_new()!
        let items = makeBox(GTK_ORIENTATION_VERTICAL, spacing: 2)
        for action in content.actions {
            let item = makeButton(action.title, classes: action == .stop ? ["flat", "error"] : ["flat"]) { [weak self] in
                gtk_popover_popdown(cast(popover))
                // Look the VM up again: it may have changed since this menu was made.
                guard let self, let machine = model.virtualMachines.first(where: { $0.id == content.id }) else { return }
                model.request(action, for: machine)
            }
            gtk_box_append(cast(items), item)
        }
        gtk_popover_set_child(cast(popover), items)

        let button = gtk_menu_button_new()!
        gtk_menu_button_set_label(opaque(button), "Actions")
        gtk_menu_button_set_popover(opaque(button), popover)
        // Not a tooltip: that would cover the open menu.
        pvm_set_accessible_label(button, "Actions for \(content.name)")
        gtk_widget_set_valign(button, GTK_ALIGN_CENTER)
        return button
    }
}
