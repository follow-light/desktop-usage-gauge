// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ReclaudeGauge",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "ReclaudeGauge", path: "Sources/ReclaudeGauge"),
        .testTarget(name: "ReclaudeGaugeTests", dependencies: ["ReclaudeGauge"])
    ]
)
