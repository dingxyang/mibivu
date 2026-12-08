// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Mibivu",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Mibivu", targets: ["Mibivu"])],
    targets: [
        .target(name: "DarwinSampling"),
        .target(name: "RecorderCore", dependencies: ["DarwinSampling"]),
        .executableTarget(name: "Mibivu", dependencies: ["RecorderCore"]),
        .testTarget(name: "RecorderCoreTests", dependencies: ["RecorderCore"])
    ]
)
