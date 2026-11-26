// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "BTBattery",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "BTBattery"),
        .testTarget(name: "BTBatteryTests", dependencies: ["BTBattery"]),
    ]
)
