import CLinuxDesktop
import Glibc

// Foundation's own run loop on Linux uses these two libdispatch functions for
// the same purpose. They are exported but not in a public header.
@_silgen_name("_dispatch_get_main_queue_handle_4CF")
private func dispatchMainQueueHandle() -> Int32
@_silgen_name("_dispatch_main_queue_callback_4CF")
private func dispatchMainQueueDrain(_ message: UnsafeMutableRawPointer?)

/// Lets main-actor code run while GTK's main loop owns the main thread. Without
/// this, no `Task` on the main actor would ever continue.
public enum MainLoopBridge {
    @MainActor
    public static func install() {
        g_unix_fd_add_full(G_PRIORITY_DEFAULT, dispatchMainQueueHandle(), G_IO_IN, { descriptor, _, _ in
            // Clear the wake-up first. Otherwise the loop spins and GTK never
            // gets to draw.
            var count: UInt64 = 0
            _ = read(descriptor, &count, MemoryLayout<UInt64>.size)
            dispatchMainQueueDrain(nil)
            return 1
        }, nil, nil)
    }
}
