// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "EZVIZMonitor",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "EZVIZMonitor", targets: ["EZVIZMonitor"])],
    targets: [
        .target(name: "EZVIZMonitorCore"),
        .executableTarget(name: "EZVIZMonitor", dependencies: ["EZVIZMonitorCore"]),
        .testTarget(name: "EZVIZMonitorCoreTests", dependencies: ["EZVIZMonitorCore"]),
    ]
)
