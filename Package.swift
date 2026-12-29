// swift-tools-version: 6.0
import PackageDescription

// The macOS app is built by ProxVMManager.xcodeproj, which compiles the same
// shared files. This package builds the shared core, its tests, and the Linux app.
let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

var targets: [Target] = [
    .target(
        name: "ProxmoxCore",
        path: "Sources",
        exclude: ["App/ProxVMManagerApp.swift", "Views", "macOS", "Linux"],
        sources: ["App", "Models", "Networking", "Persistence"],
        swiftSettings: swift5
    ),
    .testTarget(
        name: "ProxmoxCoreTests",
        dependencies: ["ProxmoxCore"],
        path: "Tests",
        exclude: ["macOS", "Linux"],
        swiftSettings: swift5
    )
]
var products: [Product] = []

#if os(Linux)
targets += [
    // GTK 4, libadwaita, libsoup 3, and GLib, called through their C interfaces.
    .systemLibrary(
        name: "CLinuxDesktop",
        path: "Sources/Linux/CLinuxDesktop",
        pkgConfig: "libadwaita-1 libsoup-3.0",
        providers: [.apt(["libadwaita-1-dev", "libsoup-3.0-dev", "glib-networking"])]
    ),
    .target(
        name: "LinuxPlatform",
        dependencies: ["ProxmoxCore", "CLinuxDesktop"],
        path: "Sources/Linux/LinuxPlatform",
        swiftSettings: swift5
    ),
    .executableTarget(
        name: "proxvm-manager",
        dependencies: ["ProxmoxCore", "LinuxPlatform", "CLinuxDesktop"],
        path: "Sources/Linux/App",
        swiftSettings: swift5
    ),
    .testTarget(
        name: "LinuxPlatformTests",
        dependencies: ["ProxmoxCore", "LinuxPlatform", "CLinuxDesktop"],
        path: "Tests/Linux",
        exclude: ["Support/https_server.py"],
        swiftSettings: swift5
    )
]
products.append(.executable(name: "proxvm-manager", targets: ["proxvm-manager"]))
#endif

let package = Package(
    name: "ProxVMManager",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
