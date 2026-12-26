// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "PhonePilot",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "StreamCore"),
        .executableTarget(name: "PhonePilot", dependencies: ["StreamCore"]),
        .executableTarget(name: "phonectl", dependencies: ["StreamCore"]),
        .executableTarget(name: "Checks", dependencies: ["StreamCore"], path: "Tests/StreamCoreTests")
    ]
)
