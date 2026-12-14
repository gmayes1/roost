// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RoostKit",
    platforms: [.iOS("27.1"), .macOS("27.0")],
    products: [
        .library(name: "RoostKit", targets: ["RoostKit"])
    ],
    targets: [
        .target(name: "RoostKit", resources: [.process("Display.metal")]),
        .testTarget(name: "RoostKitTests", dependencies: ["RoostKit"]),
        .executableTarget(name: "RoostBench", dependencies: ["RoostKit"]),
        .executableTarget(name: "RoostFrameCounter", dependencies: ["RoostKit"]),
    ]
)
