// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "EZVIZMonitor",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "EZVIZMonitor", targets: ["EZVIZMonitor"]),
        .executable(name: "ezviz-backend", targets: ["ezviz-backend"]),
    ],
    targets: [
        .target(name: "EZVIZMonitorCore"),
        .executableTarget(name: "EZVIZMonitor", dependencies: ["EZVIZMonitorCore"]),
        // Backend viết bằng Swift (100): chưa được app dùng, chưa đóng gói vào bundle.
        .target(name: "EZVIZBackend"),
        .executableTarget(name: "ezviz-backend", dependencies: ["EZVIZBackend"]),
        .testTarget(name: "EZVIZMonitorCoreTests", dependencies: ["EZVIZMonitorCore"]),
        .testTarget(name: "EZVIZBackendTests", dependencies: ["EZVIZBackend", "EZVIZMonitorCore"]),
    ]
)
