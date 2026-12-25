// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MageCloud",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MageCloud", path: "Sources/MageCloud")
    ]
)
