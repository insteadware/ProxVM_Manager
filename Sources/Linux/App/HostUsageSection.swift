import CLinuxDesktop
import ProxmoxCore

/// CPU, memory, and disk for each host, then its storage.
@MainActor
final class HostUsageSection {
    let widget = makeBox(GTK_ORIENTATION_VERTICAL, spacing: 12)

    /// More than a Proxmox cluster is meant to have.
    private static let maximumHosts = 64
    private static let maximumStorages = 192

    private var shownHosts: [HostNode] = []
    private var shownStorages: [HostStorage] = []

    init() {
        gtk_widget_set_visible(widget, 0)
    }

    func show(hosts allHosts: [HostNode], storages allStorages: [HostStorage]) {
        let hosts = Array(allHosts.prefix(Self.maximumHosts))
        let storages = Array(allStorages.prefix(Self.maximumStorages))
        guard hosts != shownHosts || storages != shownStorages else { return }
        shownHosts = hosts
        shownStorages = storages

        while let child = gtk_widget_get_first_child(widget) { gtk_box_remove(cast(widget), child) }
        gtk_widget_set_visible(widget, hosts.isEmpty && storages.isEmpty ? 0 : 1)
        if !hosts.isEmpty { append(allHosts.count > hosts.count ? "Hosts (first \(hosts.count) of \(allHosts.count))" : "Hosts", hosts.map(Self.row(for:))) }
        if !storages.isEmpty {
            // Three to a line, so a line looks like a host's three meters.
            append(allStorages.count > storages.count ? "Storage (first \(storages.count) of \(allStorages.count))" : "Storage", stride(from: 0, to: storages.count, by: 3).map { start in
                Self.row(ofThree: storages[start..<min(start + 3, storages.count)].map {
                    Self.meter("\($0.name) (\($0.location))", $0.usage)
                })
            })
        }
    }

    private func append(_ title: String, _ rows: [Widget]) {
        gtk_box_append(cast(widget), makeLabel(title, classes: ["heading"]))
        let list = gtk_list_box_new()!
        gtk_list_box_set_selection_mode(opaque(list), GTK_SELECTION_NONE)
        gtk_widget_add_css_class(list, "boxed-list")
        for content in rows {
            setMargins(content, 12)
            let row = gtk_list_box_row_new()!
            gtk_list_box_row_set_activatable(cast(row), 0)
            gtk_list_box_row_set_child(cast(row), content)
            gtk_list_box_append(opaque(list), row)
        }
        gtk_box_append(cast(widget), list)
    }

    private static func row(for host: HostNode) -> Widget {
        let name = makeLabel(host.name, classes: ["heading"])
        let summary = makeLabel(host.summary, classes: [host.isOnline ? "success" : "dim-label", "caption"])
        let content = makeBox(GTK_ORIENTATION_VERTICAL, spacing: 8, [makeBox(GTK_ORIENTATION_VERTICAL, spacing: 2, [name, summary])])
        if host.hasUsage {
            gtk_box_append(cast(content), row(ofThree: [
                meter("CPU", host.cpu), meter("Memory", host.memory), meter("System disk", host.systemDisk)
            ]))
        }
        return content
    }

    private static func row(ofThree meters: [Widget]) -> Widget {
        let empty = (meters.count..<3).map { _ in makeBox(GTK_ORIENTATION_VERTICAL, spacing: 0) }
        let row = makeBox(GTK_ORIENTATION_HORIZONTAL, spacing: 24, meters + empty)
        gtk_box_set_homogeneous(cast(row), 1)
        return row
    }

    private static func meter(_ title: String, _ usage: ResourceUsage?) -> Widget {
        let name = gtk_label_new(title)!
        gtk_label_set_xalign(opaque(name), 0)
        gtk_label_set_ellipsize(opaque(name), PANGO_ELLIPSIZE_MIDDLE)
        gtk_widget_set_hexpand(name, 1)
        gtk_widget_set_tooltip_text(name, title)
        let percent = gtk_label_new(usage?.percentText ?? "—")!
        gtk_widget_add_css_class(percent, "numeric")
        if usage?.isNearlyFull == true { gtk_widget_add_css_class(percent, "error") }

        let bar = gtk_progress_bar_new()!
        gtk_progress_bar_set_fraction(opaque(bar), usage?.fraction ?? 0)
        if usage?.isNearlyFull == true { gtk_widget_add_css_class(bar, "nearly-full") }

        return makeBox(GTK_ORIENTATION_VERTICAL, spacing: 4, [
            makeBox(GTK_ORIENTATION_HORIZONTAL, spacing: 6, [name, percent]),
            bar,
            makeLabel(usage?.detail ?? "Not available", classes: ["dim-label", "caption"])
        ])
    }

    /// GTK has no ready-made style for a red progress bar.
    static func installStyle() {
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(provider, "progressbar.nearly-full > trough > progress { background-color: @error_color; }")
        gtk_style_context_add_provider_for_display(
            gdk_display_get_default(), OpaquePointer(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION)
        )
        g_object_unref(UnsafeMutableRawPointer(provider))
    }
}
