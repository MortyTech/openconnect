// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenConnect",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "OpenConnectCore"),
        .executableTarget(name: "openconnect-helper", dependencies: ["OpenConnectCore"]),
        .executableTarget(name: "OpenConnect", dependencies: ["OpenConnectCore"]),
        .testTarget(name: "OpenConnectCoreTests", dependencies: ["OpenConnectCore"]),
    ],
    swiftLanguageModes: [.v5]
)
