// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Mibivu",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Mibivu", targets: ["Mibivu"])],
    targets: [
        .target(name: "DarwinSampling"),
        .target(name: "RecorderCore", dependencies: ["DarwinSampling"]),
        .target(name: "DiskCore"),
        .target(name: "AgentInspectorCore", dependencies: ["DarwinSampling", "DiskCore"]),
        .executableTarget(name: "Mibivu", dependencies: ["RecorderCore", "DiskCore", "AgentInspectorCore"]),
        .testTarget(name: "RecorderCoreTests", dependencies: ["RecorderCore"]),
        .testTarget(name: "DiskCoreTests", dependencies: ["DiskCore"]),
        .testTarget(name: "AgentInspectorCoreTests", dependencies: ["AgentInspectorCore"])
    ]
)
