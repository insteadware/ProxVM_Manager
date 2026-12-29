import AppKit
import Foundation

@MainActor
final class MacSessionEndMonitor: SessionEndMonitoring {
    private let observers = LifecycleObserverController()

    func start(onEnd: @escaping @MainActor (SessionEndReason) async -> Void) {
        let sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in await onEnd(.sleep) }
        }
        observers.add(sleepObserver)

        let userSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in await onEnd(.userSwitch) }
        }
        observers.add(userSwitchObserver)

        let lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: nil
        ) { _ in
            Task { @MainActor in await onEnd(.screenLock) }
        }
        observers.add(lockObserver)
    }
}

/// Owns notification tokens outside the main actor so their removal can happen
/// safely when the app model is released, without actor-isolated deinit work.
private final class LifecycleObserverController {
    private var observers: [NSObjectProtocol] = []

    func add(_ observer: NSObjectProtocol) {
        observers.append(observer)
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }
}
