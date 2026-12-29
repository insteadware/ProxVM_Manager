import CLinuxDesktop
import Foundation
import Glibc
import XCTest
@testable import LinuxPlatform
@testable import ProxmoxCore

/// Uses a private D-Bus daemon with a stand-in for logind.
@MainActor
final class LinuxSessionEndMonitorTests: XCTestCase {
    private var bus: OpaquePointer!
    private var logind: FakeLogind!
    private var connection: OpaquePointer!
    private var monitor: LinuxSessionEndMonitor!
    private var reasons: [SessionEndReason] = []
    private var sleepWasHeldDuringDisconnect = false

    override func setUp() async throws {
        bus = g_test_dbus_new(G_TEST_DBUS_NONE)
        g_test_dbus_up(bus)
        let address = String(cString: g_test_dbus_get_bus_address(bus))
        logind = try FakeLogind(address: address)
        connection = try FakeLogind.connect(address)
        monitor = LinuxSessionEndMonitor(systemBus: connection, sessionBus: connection)
        monitor.start { [weak self] reason in
            guard let self else { return }
            sleepWasHeldDuringDisconnect = logind.isSleepHeld
            reasons.append(reason)
        }
        await pump()
    }

    override func tearDown() async throws {
        logind.stop()
        g_dbus_connection_close_sync(connection, nil, nil)
        g_test_dbus_stop(bus)
    }

    func testSleepIsHeldBackUntilTheSessionIsClosed() async {
        XCTAssertTrue(logind.isSleepHeld)

        logind.emit("/org/freedesktop/login1", "org.freedesktop.login1.Manager", "PrepareForSleep", "(true,)")
        await pump()
        XCTAssertEqual(reasons, [.sleep])
        XCTAssertTrue(sleepWasHeldDuringDisconnect)
        XCTAssertFalse(logind.isSleepHeld)

        logind.emit("/org/freedesktop/login1", "org.freedesktop.login1.Manager", "PrepareForSleep", "(false,)")
        await pump()
        XCTAssertEqual(reasons, [.sleep])
        XCTAssertTrue(logind.isSleepHeld)
    }

    func testEveryKindOfLockSignalEndsTheSession() async {
        let own = "/org/freedesktop/login1/session/own"
        let signals = [
            (own, "org.freedesktop.login1.Session", "Lock", "()"),
            (own, "org.freedesktop.DBus.Properties", "PropertiesChanged", "('org.freedesktop.login1.Session', {'LockedHint': <true>}, @as [])"),
            ("/org/gnome/ScreenSaver", "org.gnome.ScreenSaver", "ActiveChanged", "(true,)"),
            ("/ScreenSaver", "org.freedesktop.ScreenSaver", "ActiveChanged", "(true,)")
        ]
        for (index, signal) in signals.enumerated() {
            logind.emit(signal.0, signal.1, signal.2, signal.3)
            await pump()
            XCTAssertEqual(reasons, Array(repeating: .screenLock, count: index + 1), signal.1)
        }
    }

    func testSwitchingToAnotherUserEndsTheSession() async {
        let change = "('org.freedesktop.login1.Session', {'Active': <false>}, @as [])"
        logind.emit("/org/freedesktop/login1/session/other", "org.freedesktop.DBus.Properties", "PropertiesChanged", change)
        await pump()
        XCTAssertEqual(reasons, [])
        logind.emit("/org/freedesktop/login1/session/own", "org.freedesktop.DBus.Properties", "PropertiesChanged", change)
        await pump()
        XCTAssertEqual(reasons, [.userSwitch])
    }

    func testDesktopWithoutAScreenSaverServiceIsReported() {
        XCTAssertEqual(monitor.limitation?.contains("may not announce when the screen is locked"), true)
        logind.requestName("org.gnome.ScreenSaver")
        let informed = LinuxSessionEndMonitor(systemBus: connection, sessionBus: connection)
        informed.start { _ in }
        XCTAssertNil(informed.limitation)
    }

    func testUnrelatedSignalsKeepTheSession() async {
        let own = "/org/freedesktop/login1/session/own"
        logind.emit("/org/freedesktop/login1/session/other", "org.freedesktop.login1.Session", "Lock", "()")
        logind.emit(own, "org.freedesktop.DBus.Properties", "PropertiesChanged", "('org.freedesktop.login1.Session', {'LockedHint': <false>}, @as [])")
        logind.emit(own, "org.freedesktop.DBus.Properties", "PropertiesChanged", "('org.freedesktop.login1.Session', {'IdleHint': <true>, 'Active': <true>}, @as [])")
        logind.emit("/ScreenSaver", "org.freedesktop.ScreenSaver", "ActiveChanged", "(false,)")
        await pump()
        XCTAssertEqual(reasons, [])
    }

    func testMissingBusesAreReported() {
        let monitor = LinuxSessionEndMonitor(systemBus: nil, sessionBus: nil)
        monitor.start { _ in }
        XCTAssertNotNil(monitor.limitation)
    }

    /// Runs GLib's main loop and main-actor tasks for a moment.
    private func pump() async {
        for _ in 0..<15 {
            while g_main_context_iteration(nil, 0) != 0 {}
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

/// Answers the logind calls the monitor makes, on its own thread because the
/// monitor makes them synchronously.
private final class FakeLogind: @unchecked Sendable {
    private let context = g_main_context_new()!
    private let connection: OpaquePointer
    private let lock = NSLock()
    private var isRunning = true
    private var heldPipes: [Int32] = []

    private static let introspection = """
    <node>
      <interface name='org.freedesktop.login1.Manager'>
        <method name='Inhibit'>
          <arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/><arg type='s' direction='in'/>
          <arg type='h' direction='out'/>
        </method>
      </interface>
      <interface name='org.freedesktop.login1.Session'><property name='User' type='(uo)' access='read'/></interface>
    </node>
    """

    static func connect(_ address: String) throws -> OpaquePointer {
        let flags = GDBusConnectionFlags(rawValue: G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT.rawValue | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION.rawValue)
        return try XCTUnwrap(g_dbus_connection_new_for_address_sync(address, flags, nil, nil, nil))
    }

    init(address: String) throws {
        let ownContext = context
        g_main_context_push_thread_default(ownContext)
        defer { g_main_context_pop_thread_default(ownContext) }
        connection = try Self.connect(address)

        let node = try XCTUnwrap(g_dbus_node_info_new_for_xml(Self.introspection, nil))
        var table = GDBusInterfaceVTable()
        table.method_call = { _, _, _, _, _, _, invocation, data in
            Unmanaged<FakeLogind>.fromOpaque(data!).takeUnretainedValue().inhibit(invocation!)
        }
        table.get_property = { _, _, path, _, _, _, _ in
            let uid = String(cString: path!).hasSuffix("/own") ? getuid() : getuid() + 1
            return g_variant_parse(nil, "(uint32 \(uid), objectpath '/user')", nil, nil, nil)
        }
        let data = Unmanaged.passUnretained(self).toOpaque()
        for (path, interface) in [
            ("/org/freedesktop/login1", "org.freedesktop.login1.Manager"),
            ("/org/freedesktop/login1/session/own", "org.freedesktop.login1.Session"),
            ("/org/freedesktop/login1/session/other", "org.freedesktop.login1.Session")
        ] {
            XCTAssertNotEqual(g_dbus_connection_register_object(connection, path, g_dbus_node_info_lookup_interface(node, interface), &table, data, nil, nil), 0)
        }
        requestName("org.freedesktop.login1")
        Thread { [self] in
            while lock.withLock({ isRunning }) { g_main_context_iteration(context, 1) }
        }.start()
    }

    func requestName(_ name: String) {
        let reply = g_dbus_connection_call_sync(
            connection, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
            g_variant_parse(nil, "('\(name)', uint32 0)", nil, nil, nil), nil, G_DBUS_CALL_FLAGS_NONE, -1, nil, nil
        )
        XCTAssertNotNil(reply)
        if let reply { g_variant_unref(reply) }
    }

    func stop() {
        lock.withLock { isRunning = false }
        g_main_context_wakeup(context)
    }

    func emit(_ path: String, _ interface: String, _ signal: String, _ parameters: String) {
        XCTAssertNotEqual(g_dbus_connection_emit_signal(connection, nil, path, interface, signal, g_variant_parse(nil, parameters, nil, nil, nil), nil), 0)
        g_dbus_connection_flush_sync(connection, nil, nil)
    }

    /// True while a client keeps an inhibitor open: its pipe has no end of file.
    var isSleepHeld: Bool {
        lock.withLock {
            heldPipes.contains { descriptor in
                var byte: UInt8 = 0
                return read(descriptor, &byte, 1) != 0
            }
        }
    }

    private func inhibit(_ invocation: OpaquePointer) {
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&ends), 0)
        g_unix_set_fd_nonblocking(ends[0], 1, nil)
        lock.withLock { heldPipes.append(ends[0]) }
        let list = g_unix_fd_list_new()
        g_unix_fd_list_append(list, ends[1], nil)
        close(ends[1])
        g_dbus_method_invocation_return_value_with_unix_fd_list(invocation, g_variant_parse(nil, "(handle 0,)", nil, nil, nil), list)
        g_object_unref(list)
    }
}
