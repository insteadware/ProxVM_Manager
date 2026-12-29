import CLinuxDesktop

typealias Widget = UnsafeMutablePointer<GtkWidget>

/// GObject types Swift sees as structs need a typed pointer, the others an
/// opaque one. Both are the same address as the widget.
func cast<Parent>(_ widget: Widget) -> UnsafeMutablePointer<Parent> {
    UnsafeMutableRawPointer(widget).assumingMemoryBound(to: Parent.self)
}

func opaque(_ widget: Widget) -> OpaquePointer { OpaquePointer(widget) }

private final class Handler {
    let call: @MainActor (String?) -> Void
    init(_ call: @escaping @MainActor (String?) -> Void) { self.call = call }
}

@MainActor
private func connect(_ object: UnsafeMutableRawPointer, _ signal: String, _ callback: GCallback, _ handler: @escaping @MainActor (String?) -> Void) {
    g_signal_connect_data(
        object, signal, callback,
        Unmanaged.passRetained(Handler(handler)).toOpaque(),
        { data, _ in Unmanaged<Handler>.fromOpaque(data!).release() },
        GConnectFlags(rawValue: 0)
    )
}

/// For signals without arguments, such as "clicked" and "changed".
@MainActor
func onSignal(_ object: UnsafeMutableRawPointer, _ signal: String, _ handler: @escaping @MainActor () -> Void) {
    let callback: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Void = { _, data in
        MainActor.assumeIsolated { Unmanaged<Handler>.fromOpaque(data).takeUnretainedValue().call(nil) }
    }
    connect(object, signal, unsafeBitCast(callback, to: GCallback.self)) { _ in handler() }
}

/// For an alert's "response", which carries the chosen response's name.
@MainActor
func onResponse(_ dialog: Widget, _ handler: @escaping @MainActor (String) -> Void) {
    let callback: @convention(c) (UnsafeMutableRawPointer, UnsafePointer<CChar>, UnsafeMutableRawPointer) -> Void = { _, response, data in
        let name = String(cString: response)
        MainActor.assumeIsolated { Unmanaged<Handler>.fromOpaque(data).takeUnretainedValue().call(name) }
    }
    connect(dialog, "response", unsafeBitCast(callback, to: GCallback.self)) { handler($0 ?? "") }
}

/// Lets Return answer an alert. libadwaita 1.5 can focus the scroll area around
/// the message instead of a button. It does so once the alert is on screen, so
/// this runs with the first frames drawn there.
@MainActor
func focusFirstButton(in dialog: Widget) {
    gtk_widget_add_tick_callback(dialog, { dialog, _, _ in
        guard let dialog, let focused = gtk_root_get_focus(gtk_widget_get_root(dialog)),
              gtk_widget_is_ancestor(focused, dialog) != 0 else {
            return 1 // Not focused yet: try again with the next frame.
        }
        if g_type_is_a(pvm_type_of(focused), gtk_button_get_type()) != 0 { return 0 }
        return gtk_widget_child_focus(dialog, GTK_DIR_TAB_FORWARD)
    }, nil, nil)
}

@MainActor
func makeBox(_ orientation: GtkOrientation, spacing: Int32, _ children: [Widget] = []) -> Widget {
    let box = gtk_box_new(orientation, spacing)!
    for child in children { gtk_box_append(cast(box), child) }
    return box
}

@MainActor
func makeLabel(_ text: String, classes: [String] = [], selectable: Bool = false) -> Widget {
    let label = gtk_label_new(text)!
    gtk_label_set_wrap(opaque(label), 1)
    gtk_label_set_xalign(opaque(label), 0)
    gtk_label_set_selectable(opaque(label), selectable ? 1 : 0)
    for name in classes { gtk_widget_add_css_class(label, name) }
    return label
}

@MainActor
func makeButton(_ title: String, classes: [String] = [], _ action: @escaping @MainActor () -> Void) -> Widget {
    let button = gtk_button_new_with_label(title)!
    for name in classes { gtk_widget_add_css_class(button, name) }
    onSignal(button, "clicked", action)
    return button
}

@MainActor
func setMargins(_ widget: Widget, _ margin: Int32) {
    gtk_widget_set_margin_top(widget, margin)
    gtk_widget_set_margin_bottom(widget, margin)
    gtk_widget_set_margin_start(widget, margin)
    gtk_widget_set_margin_end(widget, margin)
}

@MainActor
func text(of entry: Widget) -> String {
    String(cString: gtk_editable_get_text(opaque(entry)))
}

/// Leaves an unchanged entry alone, so the cursor does not move while typing.
@MainActor
func setText(_ value: String, of entry: Widget) {
    if text(of: entry) != value { gtk_editable_set_text(opaque(entry), value) }
}
