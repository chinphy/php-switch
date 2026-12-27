// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PHPSwitch",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PHPSwitch", path: "src")
    ]
)
