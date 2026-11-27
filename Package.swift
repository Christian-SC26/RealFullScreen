// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RealFullScreen",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RealFullScreen", targets: ["RealFullScreen"]),
    ],
    targets: [
        .target(name: "RealFullScreen"),
        .testTarget(
            name: "RealFullScreenTests",
            dependencies: ["RealFullScreen"]
        ),
    ]
)
