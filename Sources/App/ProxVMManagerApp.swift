import SwiftUI

@main
@MainActor
struct ProxVMManagerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("ProxVM Manager") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 620)
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .sidebar) {
                Button("Refresh Virtual Machines") {
                    Task { await model.refresh() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!model.isConnected)

                Button("Disconnect and Clear Session") {
                    Task { await model.disconnect() }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!model.isConnected)
            }
        }

        Settings {
            SecuritySettingsView()
                .environment(model)
        }
    }
}
