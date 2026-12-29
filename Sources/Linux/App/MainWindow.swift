import CLinuxDesktop
import Foundation
import Observation
import ProxmoxCore

@MainActor
final class MainWindow {
    private let model: AppModel
    private let window: Widget
    private let stack = gtk_stack_new()!
    private let title = adw_window_title_new("ProxVM Manager", nil)!
    private let banner = adw_banner_new("")!
    private let connectionPage: ConnectionPage
    private let inventoryPage: InventoryPage
    private var refreshButton: Widget!
    private var disconnectButton: Widget!

    private var trustDialog: (id: UUID, widget: Widget)?
    private var actionDialog: (request: VMActionRequest, widget: Widget)?
    private var isShowingError = false
    private var shownPhase: AppModel.Phase?

    init(application: UnsafeMutablePointer<GtkApplication>, model: AppModel, limitation: String?) {
        self.model = model
        window = adw_application_window_new(application)!
        connectionPage = ConnectionPage(model: model, limitation: limitation)
        inventoryPage = InventoryPage(model: model)

        gtk_window_set_title(cast(window), "ProxVM Manager")
        gtk_window_set_default_size(cast(window), 760, 800)

        refreshButton = makeButton("Refresh") { [weak self] in Task { await self?.model.refresh() } }
        disconnectButton = makeButton("Disconnect") { [weak self] in Task { await self?.model.disconnect() } }
        let header = adw_header_bar_new()!
        adw_header_bar_set_title_widget(opaque(header), title)
        adw_header_bar_pack_start(opaque(header), refreshButton)
        adw_header_bar_pack_end(opaque(header), disconnectButton)

        adw_banner_set_use_markup(opaque(banner), 0)
        adw_banner_set_button_label(opaque(banner), "Dismiss")
        onSignal(banner, "button-clicked") { [weak self] in self?.model.noticeMessage = nil }

        gtk_stack_add_named(opaque(stack), connectionPage.widget, "connection")
        gtk_stack_add_named(opaque(stack), inventoryPage.widget, "inventory")

        let view = adw_toolbar_view_new()!
        adw_toolbar_view_add_top_bar(opaque(view), header)
        adw_toolbar_view_add_top_bar(opaque(view), banner)
        adw_toolbar_view_set_content(opaque(view), stack)
        adw_application_window_set_content(cast(window), view)

        // Each part redraws only when something it read has changed.
        observe { [weak self] in self?.renderWindow() }
        observe { [weak self] in self?.connectionPage.render() }
        observe { [weak self] in self?.inventoryPage.render() }
        observe { [weak self] in self?.renderTrustDialog() }
        observe { [weak self] in self?.renderActionDialog() }
        observe { [weak self] in self?.renderError() }
    }

    func present() {
        gtk_window_present(cast(window))
    }

    private func observe(_ render: @escaping @MainActor () -> Void) {
        withObservationTracking(render) { [weak self] in
            Task { @MainActor in self?.observe(render) }
        }
    }

    private func renderWindow() {
        let phase = model.phase
        let isConnected = phase == .connected
        adw_window_title_set_title(opaque(title), model.activeEndpoint?.displayLabel ?? "ProxVM Manager")
        adw_window_title_set_subtitle(opaque(title), model.activeEndpoint?.networkLabel ?? "")

        if phase != shownPhase {
            shownPhase = phase
            gtk_stack_set_visible_child_name(opaque(stack), isConnected ? "inventory" : "connection")
            focusConnectionPage()
        }
        gtk_widget_set_visible(refreshButton, isConnected ? 1 : 0)
        gtk_widget_set_sensitive(refreshButton, model.isRefreshing ? 0 : 1)
        gtk_widget_set_visible(disconnectButton, isConnected ? 1 : 0)

        let notice = model.noticeMessage
        if let notice { adw_banner_set_title(opaque(banner), notice) }
        adw_banner_set_revealed(opaque(banner), notice == nil ? 0 : 1)
    }

    /// Never takes the keyboard away from an open dialog.
    private func focusConnectionPage() {
        guard model.phase == .disconnected, adw_application_window_get_visible_dialog(cast(window)) == nil else { return }
        connectionPage.focus()
    }

    private func renderTrustDialog() {
        let challenge = model.trustChallenge
        if let trustDialog, trustDialog.id != challenge?.id {
            // The session was ended while the question was open.
            self.trustDialog = nil
            adw_dialog_force_close(cast(trustDialog.widget))
        }
        guard let challenge, trustDialog == nil else { return }
        let dialog = TrustDialog.present(challenge, over: window) { [weak self] approved in
            guard let self, trustDialog?.id == challenge.id else { return }
            trustDialog = nil
            model.resolveTrustChallenge(approved: approved)
        }
        trustDialog = (challenge.id, dialog)
    }

    /// Every action is confirmed, and the question names the VM.
    private func renderActionDialog() {
        let request = model.actionRequest
        if let actionDialog, actionDialog.request != request {
            // The session was ended while the question was open.
            self.actionDialog = nil
            adw_dialog_force_close(cast(actionDialog.widget))
        }
        guard let request, actionDialog == nil else { return }
        let dialog = UnsafeMutableRawPointer(adw_alert_dialog_new(
            "\(request.action.title)?", request.action.confirmationMessage(for: request.vm)
        )!).assumingMemoryBound(to: GtkWidget.self)
        adw_alert_dialog_add_response(cast(dialog), "cancel", "Cancel")
        adw_alert_dialog_add_response(cast(dialog), "confirm", request.action.title)
        adw_alert_dialog_set_response_appearance(cast(dialog), "confirm", request.action == .stop ? ADW_RESPONSE_DESTRUCTIVE : ADW_RESPONSE_SUGGESTED)
        adw_alert_dialog_set_default_response(cast(dialog), "cancel")
        adw_alert_dialog_set_close_response(cast(dialog), "cancel")
        onResponse(dialog) { [weak self] response in
            guard let self, actionDialog?.request == request, model.actionRequest == request else { return }
            actionDialog = nil
            if response == "confirm" { model.confirmRequestedAction() } else { model.actionRequest = nil }
        }
        actionDialog = (request, dialog)
        adw_dialog_present(cast(dialog), window)
        focusFirstButton(in: dialog)
    }

    private func renderError() {
        guard let message = model.errorMessage, !isShowingError else { return }
        isShowingError = true
        let dialog = UnsafeMutableRawPointer(adw_alert_dialog_new("ProxVM Manager", message)!)
            .assumingMemoryBound(to: GtkWidget.self)
        adw_alert_dialog_add_response(cast(dialog), "ok", "OK")
        adw_alert_dialog_set_default_response(cast(dialog), "ok")
        adw_alert_dialog_set_close_response(cast(dialog), "ok")
        onResponse(dialog) { [weak self] _ in
            guard let self else { return }
            isShowingError = false
            // Keep a newer message that arrived while this one was open.
            if model.errorMessage == message { model.errorMessage = nil } else { renderError() }
            // The dialog still counts as visible while it is closing.
            Task { self.focusConnectionPage() }
        }
        adw_dialog_present(cast(dialog), window)
        focusFirstButton(in: dialog)
    }
}
