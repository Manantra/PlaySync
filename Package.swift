// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PlaySync",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "PlaySync", path: "Sources"),
        .testTarget(name: "PlaySyncTests", dependencies: ["PlaySync"], path: "TestsSwift")
    ]
)
