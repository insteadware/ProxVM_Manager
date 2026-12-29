import CLinuxDesktop
import Glibc
import ProxmoxCore

/// Reports sleep and screen lock through D-Bus.
///
/// Sleep comes from logind, which is asked to wait until the session is closed.
/// A lock comes from logind's session or from the desktop's screen saver
/// interface, because desktops differ in which of them they announce.
@MainActor
public final class LinuxSessionEndMonitor: SessionEndMonitoring {
    /// What cannot be detected on this computer, for the user, or nil.
    public private(set) var limitation: String?

    private static let screenSavers = [
        "org.freedesktop.ScreenSaver", "org.gnome.ScreenSaver", "org.cinnamon.ScreenSaver",
        "org.mate.ScreenSaver", "org.xfce.ScreenSaver"
    ]

    private let systemBus: OpaquePointer?
    private let sessionBus: OpaquePointer?
    private var onEnd: (@MainActor (SessionEndReason) async -> Void)?
    private var sleepDelay: Int32 = -1

    /// Uses the computer's own buses unless a test passes others. Must be
    /// created on the thread that runs the GLib main loop.
    public init(
        systemBus: OpaquePointer? = g_bus_get_sync(G_BUS_TYPE_SYSTEM, nil, nil),
        sessionBus: OpaquePointer? = g_bus_get_sync(G_BUS_TYPE_SESSION, nil, nil)
    ) {
        self.systemBus = systemBus
        self.sessionBus = sessionBus
    }

    public func start(onEnd: @escaping @MainActor (SessionEndReason) async -> Void) {
        self.onEnd = onEnd

        if let systemBus {
            g_dbus_connection_set_exit_on_close(systemBus, 0)
            subscribe(systemBus, sender: "org.freedesktop.login1", interface: "org.freedesktop.login1.Manager", signal: "PrepareForSleep") { monitor, _, parameters in
                monitor.sleepChanged(goingToSleep: pvm_signal_flag(parameters) != 0)
            }
            subscribe(systemBus, sender: "org.freedesktop.login1", interface: "org.freedesktop.login1.Session", signal: "Lock") { monitor, path, _ in
                monitor.sessionEnded(path, .screenLock)
            }
            subscribe(systemBus, sender: "org.freedesktop.login1", interface: "org.freedesktop.DBus.Properties", signal: "PropertiesChanged") { monitor, path, parameters in
                if pvm_signal_locks_session(parameters) != 0 { monitor.sessionEnded(path, .screenLock) }
                if pvm_signal_deactivates_session(parameters) != 0 { monitor.sessionEnded(path, .userSwitch) }
            }
            sleepDelay = pvm_delay_sleep(systemBus)
        }
        if let sessionBus {
            for interface in Self.screenSavers {
                subscribe(sessionBus, sender: nil, interface: interface, signal: "ActiveChanged") { monitor, _, parameters in
                    if pvm_signal_flag(parameters) != 0 { monitor.end(.screenLock) }
                }
            }
        }

        // The services have the same names as the interfaces. A desktop without
        // any of them may still lock the screen, but probably does not say so.
        let announcesLock = sessionBus.map { bus in Self.screenSavers.contains { pvm_has_name_owner(bus, $0) != 0 } } ?? false
        if sleepDelay < 0, !announcesLock {
            limitation = "This desktop does not announce screen lock or sleep, so the session may stay open then. Disconnect before you leave."
        } else if sleepDelay < 0 {
            limitation = "This computer does not announce sleep, so the session stays open then. Disconnect before it sleeps."
        } else if !announcesLock {
            limitation = "This desktop may not announce when the screen is locked, so the session may stay open then. Disconnect before you leave."
        }
    }

    private func sleepChanged(goingToSleep: Bool) {
        guard goingToSleep else {
            // Awake again: be ready to hold back the next sleep.
            if sleepDelay < 0, let systemBus { sleepDelay = pvm_delay_sleep(systemBus) }
            return
        }
        Task {
            await onEnd?(.sleep)
            if sleepDelay >= 0 { close(sleepDelay) }
            sleepDelay = -1
        }
    }

    private func sessionEnded(_ path: UnsafePointer<CChar>?, _ reason: SessionEndReason) {
        // Another user's own session on this computer may have changed.
        guard let systemBus, let path, pvm_is_own_session(systemBus, path) != 0 else { return }
        end(reason)
    }

    private func end(_ reason: SessionEndReason) {
        Task { await onEnd?(reason) }
    }

    private typealias Handler = @MainActor (LinuxSessionEndMonitor, UnsafePointer<CChar>?, OpaquePointer?) -> Void

    private final class Subscription {
        weak var monitor: LinuxSessionEndMonitor?
        let handler: Handler
        init(monitor: LinuxSessionEndMonitor, handler: @escaping Handler) {
            self.monitor = monitor
            self.handler = handler
        }
    }

    private func subscribe(
        _ bus: OpaquePointer,
        sender: String?,
        interface: String,
        signal: String,
        handler: @escaping Handler
    ) {
        let subscription = Unmanaged.passRetained(Subscription(monitor: self, handler: handler)).toOpaque()
        g_dbus_connection_signal_subscribe(
            bus, sender, interface, signal, nil, nil, G_DBUS_SIGNAL_FLAGS_NONE,
            { _, _, path, _, _, parameters, data in
                // GLib delivers signals on the thread that subscribed.
                MainActor.assumeIsolated {
                    let subscription = Unmanaged<Subscription>.fromOpaque(data!).takeUnretainedValue()
                    if let monitor = subscription.monitor { subscription.handler(monitor, path, parameters) }
                }
            },
            subscription,
            { Unmanaged<Subscription>.fromOpaque($0!).release() }
        )
    }
}
