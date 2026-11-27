// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GameFullScreen",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GameFullScreen", targets: ["GameFullScreen"]),
    ],
    targets: [
        .target(name: "GameFullScreen"),
        .testTarget(
            name: "GameFullScreenTests",
            dependencies: ["GameFullScreen"]
        ),
    ]
)
