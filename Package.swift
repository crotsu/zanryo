// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "zanryo",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ZanryoCore", path: "Sources/Core"),
        .executableTarget(name: "zanryo", dependencies: ["ZanryoCore"], path: "Sources/App"),
        .testTarget(name: "ZanryoCoreTests", dependencies: ["ZanryoCore"], path: "Tests/CoreTests"),
    ]
)
