// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RealFullScreen",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RealFullScreen", targets: ["RealFullScreen"]),
        .library(name: "RealFullScreenPublic", targets: ["RealFullScreenPublic"]),
    ],
    targets: [
        .target(name: "RealFullScreen"),
        .target(name: "RealFullScreenPublic"),
        .testTarget(
            name: "RealFullScreenTests",
            dependencies: ["RealFullScreen"]
        ),
        .testTarget(
            name: "RealFullScreenPublicTests",
            dependencies: ["RealFullScreenPublic"]
        ),
    ]
)
