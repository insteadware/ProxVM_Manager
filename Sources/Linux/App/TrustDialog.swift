import CLinuxDesktop
import ProxmoxCore

@MainActor
enum TrustDialog {
    /// Asks about a certificate that failed validation. Nothing is connected
    /// while this is open.
    static func present(_ challenge: TrustChallenge, over window: Widget, decision: @escaping @MainActor (Bool) -> Void) -> Widget {
        let isChange = challenge.isCertificateChange
        let dialog = UnsafeMutableRawPointer(adw_alert_dialog_new(
            isChange ? "Warning: This Server's Certificate Has Changed" : "Verify This Server Certificate",
            isChange
                ? "It is not the certificate you approved before, and this computer could not validate it."
                : "This computer could not validate the certificate for \(challenge.endpoint)."
        )!).assumingMemoryBound(to: GtkWidget.self)

        let content = makeBox(GTK_ORIENTATION_VERTICAL, spacing: 12)
        if isChange {
            gtk_box_append(cast(content), makeLabel(
                "Someone may be intercepting this connection to steal your password. This also happens when Proxmox renews or replaces its certificate. If you did not expect a change, cancel and find out why before connecting.",
                classes: ["error"]
            ))
        }
        for issue in challenge.issues {
            gtk_box_append(cast(content), makeLabel(issue, classes: ["warning"]))
        }
        gtk_box_append(cast(content), makeLabel(
            "Compare the SHA-256 fingerprint with the one shown by “pvenode cert info” on the server's own console. Use the pveproxy-ssl.pem entry if there is one, otherwise pve-ssl.pem."
        ))
        gtk_box_append(cast(content), makeLabel("Server: \(challenge.endpoint)"))
        if let previous = challenge.previousFingerprint {
            appendFingerprint("Previously approved SHA-256", previous, to: content)
        }
        appendFingerprint(isChange ? "New certificate SHA-256" : "Certificate SHA-256", challenge.fingerprint, to: content)

        let confirmation = gtk_check_button_new()!
        gtk_check_button_set_child(cast(confirmation), makeLabel(
            isChange
                ? "I know why the certificate changed, and I have independently verified the new fingerprint."
                : "I have independently verified this exact fingerprint using a trusted source."
        ))
        gtk_box_append(cast(content), confirmation)
        gtk_box_append(cast(content), makeLabel(
            "Your approval is remembered for this exact host, port, and certificate. To undo it, use Forget Saved Connection and Certificates.",
            classes: ["dim-label", "caption"]
        ))

        let scroller = gtk_scrolled_window_new()!
        gtk_scrolled_window_set_policy(opaque(scroller), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC)
        gtk_scrolled_window_set_propagate_natural_height(opaque(scroller), 1)
        gtk_scrolled_window_set_child(opaque(scroller), content)
        adw_alert_dialog_set_extra_child(cast(dialog), scroller)

        adw_alert_dialog_add_response(cast(dialog), "cancel", "Cancel")
        adw_alert_dialog_add_response(cast(dialog), "trust", isChange ? "Replace Trusted Certificate" : "Trust This Certificate")
        adw_alert_dialog_set_response_appearance(cast(dialog), "trust", isChange ? ADW_RESPONSE_DESTRUCTIVE : ADW_RESPONSE_SUGGESTED)
        adw_alert_dialog_set_response_enabled(cast(dialog), "trust", 0)
        adw_alert_dialog_set_close_response(cast(dialog), "cancel")
        // Return must never approve a certificate.
        adw_alert_dialog_set_default_response(cast(dialog), "cancel")

        onSignal(confirmation, "toggled") {
            adw_alert_dialog_set_response_enabled(cast(dialog), "trust", gtk_check_button_get_active(cast(confirmation)))
        }
        onResponse(dialog) { decision($0 == "trust") }
        adw_dialog_present(cast(dialog), window)
        return dialog
    }

    private static func appendFingerprint(_ title: String, _ fingerprint: String, to box: Widget) {
        gtk_box_append(cast(box), makeLabel(title, classes: ["dim-label"]))
        // Short equal lines are easier to compare than one wrapped line.
        let pairs = fingerprint.split(separator: ":")
        let lines = stride(from: 0, to: pairs.count, by: 8).map { pairs[$0..<min($0 + 8, pairs.count)].joined(separator: ":") }
        gtk_box_append(cast(box), makeLabel(lines.joined(separator: "\n"), classes: ["monospace"], selectable: true))
    }
}
