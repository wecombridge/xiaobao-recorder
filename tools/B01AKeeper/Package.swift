// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "B01AKeeper",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "B01AKeeper", targets: ["B01AKeeper"])],
    targets: [
        .target(name: "KeeperCore", path: "Core"),
        .executableTarget(name: "B01AKeeper", dependencies: ["KeeperCore"], path: "Sources"),
        .testTarget(name: "KeeperCoreTests", dependencies: ["KeeperCore"], path: "Tests", exclude: ["Fixtures"])
    ]
)
