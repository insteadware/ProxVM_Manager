import CLinuxDesktop
import Glibc
import LinuxPlatform
import ProxmoxCore

// A crash must not write the app's memory, and so a password or ticket, to disk
// or to the system log. Swift's own crash report includes pieces of memory.
var noCoreDump = rlimit(rlim_cur: 0, rlim_max: 0)
setrlimit(__rlimit_resource_t(RLIMIT_CORE.rawValue), &noCoreDump)
for crash in [SIGQUIT, SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGTRAP] { signal(crash, SIG_DFL) }
// The TLS library would write this app's session keys to such a file.
unsetenv("SSLKEYLOGFILE")

@MainActor
private final class Launcher {
    static let shared = Launcher()
    private var window: MainWindow?

    func activate(_ application: UnsafeMutablePointer<GtkApplication>) {
        if window == nil { window = makeWindow(application) }
        window?.present()
        // Keeps other programs of this user from reading the app's memory. Not
        // earlier: desktop services identify an app through the same files, and
        // have done so by now, while no password has been entered yet.
        pvm_protect_memory()
    }

    private func makeWindow(_ application: UnsafeMutablePointer<GtkApplication>) -> MainWindow {
        let preferences = PrivateFilePreferences()
        let monitor = LinuxSessionEndMonitor()
        let model = AppModel(
            preferencesStore: ConnectionPreferencesStore(defaults: preferences),
            sessionEndMonitor: monitor,
            makeClient: { endpoint, trustedFingerprint in
                ProxmoxAPIClient(
                    endpoint: endpoint,
                    transport: SoupTransport(endpoint: endpoint, trustedFingerprint: trustedFingerprint)
                )
            }
        )
        preferences.onFailure = { [weak model] message in
            Task { @MainActor in model?.errorMessage = message }
        }
        model.errorMessage = preferences.loadFailure
        return MainWindow(application: application, model: model, limitation: monitor.limitation)
    }
}

let application = adw_application_new("io.github.insteadware.proxvmmanager", G_APPLICATION_DEFAULT_FLAGS)!
let onActivate: @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Void = { application, _ in
    MainActor.assumeIsolated {
        Launcher.shared.activate(application.assumingMemoryBound(to: GtkApplication.self))
    }
}
g_signal_connect_data(application, "activate", unsafeBitCast(onActivate, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))
MainActor.assumeIsolated { MainLoopBridge.install() }
exit(g_application_run(UnsafeMutableRawPointer(application).assumingMemoryBound(to: GApplication.self), CommandLine.argc, CommandLine.unsafeArgv))
