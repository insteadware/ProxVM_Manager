import CLinuxDesktop
import ProxmoxCore

@MainActor
final class ConnectionPage {
    let widget: Widget

    private let model: AppModel
    private let form = adw_preferences_group_new()!
    private let displayName = ConnectionPage.entry("Display name (optional)")
    private let host = ConnectionPage.entry("Host name or IP address")
    private let port = adw_spin_row_new_with_range(1, 65535, 1)!
    private let username = ConnectionPage.entry("Username, such as user@pve")
    private let password = adw_password_entry_row_new()!
    private let spinner = gtk_spinner_new()!
    private var connectButton: Widget!
    private var cancelButton: Widget!
    private var forgetButton: Widget!
    private var shownInputReset = 0

    init(model: AppModel, limitation: String?) {
        self.model = model

        adw_preferences_row_set_title(cast(port), "Port")
        adw_preferences_row_set_title(cast(password), "Password")
        for row in [displayName, host, port, username, password] {
            adw_preferences_group_add(cast(form), row)
        }

        let column = makeBox(GTK_ORIENTATION_VERTICAL, spacing: 18)
        setMargins(column, 24)
        gtk_box_append(cast(column), makeLabel("Connect to Proxmox", classes: ["title-1"]))
        gtk_box_append(cast(column), makeLabel(
            "Your password is required each time you connect and is never saved. Only the display name, host, port, username, and any certificate you approve are remembered."
        ))
        if let limitation {
            gtk_box_append(cast(column), makeLabel(limitation, classes: ["warning"]))
        }
        gtk_box_append(cast(column), form)

        let clamp = adw_clamp_new()!
        adw_clamp_set_maximum_size(opaque(clamp), 520)
        adw_clamp_set_child(opaque(clamp), column)
        let scroller = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(opaque(scroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_child(opaque(scroller), clamp)
        widget = scroller

        connectButton = makeButton("Connect Securely", classes: ["suggested-action", "pill"]) { [weak self] in self?.connect() }
        cancelButton = makeButton("Cancel", classes: ["pill"]) { [weak self] in
            Task { await self?.model.disconnect() }
        }
        forgetButton = makeButton("Forget Saved Connection and Certificates", classes: ["flat"]) { [weak self] in
            self?.model.forgetSavedMetadata()
        }
        let buttons = makeBox(GTK_ORIENTATION_HORIZONTAL, spacing: 12, [connectButton, cancelButton, spinner])
        gtk_widget_set_halign(buttons, GTK_ALIGN_CENTER)
        gtk_widget_set_halign(forgetButton, GTK_ALIGN_CENTER)
        gtk_box_append(cast(column), buttons)
        gtk_box_append(cast(column), forgetButton)
        gtk_box_append(cast(column), makeLabel(
            "Independent software. Not affiliated with Proxmox Server Solutions GmbH.",
            classes: ["dim-label", "caption"]
        ))

        render()
        onSignal(displayName, "changed") { [weak self] in self.map { $0.model.settings.displayName = text(of: $0.displayName) } }
        onSignal(host, "changed") { [weak self] in self.map { $0.model.settings.host = text(of: $0.host) } }
        onSignal(username, "changed") { [weak self] in self.map { $0.model.settings.username = text(of: $0.username) } }
        onSignal(adw_spin_row_get_adjustment(opaque(port)), "value-changed") { [weak self] in self?.readPort() }
        for row in [host, username, password] {
            onSignal(row, "entry-activated") { [weak self] in self?.connect() }
        }
    }

    func focus() {
        gtk_widget_grab_focus(model.settings.host.isEmpty ? host : password)
    }

    func render() {
        if model.inputResetCount != shownInputReset {
            // The session ended, perhaps because the screen was locked. A typed
            // password must not wait here, or show, for whoever comes next.
            shownInputReset = model.inputResetCount
            clearPassword()
        }

        let settings = model.settings
        setText(settings.displayName, of: displayName)
        setText(settings.host, of: host)
        setText(settings.username, of: username)
        if adw_spin_row_get_value(opaque(port)) != Double(settings.port) {
            adw_spin_row_set_value(opaque(port), Double(settings.port))
        }

        let isConnecting = model.phase == .connecting
        gtk_widget_set_sensitive(form, isConnecting ? 0 : 1)
        gtk_widget_set_sensitive(connectButton, isConnecting ? 0 : 1)
        gtk_widget_set_sensitive(forgetButton, isConnecting ? 0 : 1)
        gtk_widget_set_visible(cancelButton, isConnecting ? 1 : 0)
        gtk_widget_set_visible(spinner, isConnecting ? 1 : 0)
        gtk_spinner_set_spinning(opaque(spinner), isConnecting ? 1 : 0)
    }

    private func connect() {
        guard model.phase == .disconnected else { return }
        // Take over a port that was typed but not confirmed with Return.
        adw_spin_row_update(opaque(port))
        model.password = text(of: password)
        clearPassword()
        Task { await model.connect() }
    }

    private func clearPassword() {
        gtk_editable_set_text(opaque(password), "")
        // Hide the next password again if the eye button had revealed this one.
        if let text = gtk_editable_get_delegate(opaque(password)) { gtk_text_set_visibility(UnsafeMutablePointer(text), 0) }
    }

    private func readPort() {
        let value = Int(adw_spin_row_get_value(opaque(port)))
        if model.settings.port != value { model.settings.port = value }
    }

    private static func entry(_ title: String) -> Widget {
        let row = adw_entry_row_new()!
        adw_preferences_row_set_title(cast(row), title)
        return row
    }
}
