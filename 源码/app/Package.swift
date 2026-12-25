// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MarkWrite",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "MarkWrite",
            path: "Sources/MarkWrite"
        )
    ]
)
