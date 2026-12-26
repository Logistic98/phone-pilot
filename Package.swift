// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "PhonePilot",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "StreamCore"),
        .target(name: "PhonePilot", dependencies: ["StreamCore"]),
    ]
)
