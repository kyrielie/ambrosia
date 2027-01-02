// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AmbrosiaShared",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "AmbrosiaShared",
            targets: ["AmbrosiaShared"]
        )
    ],
    targets: [
        .target(
            name: "AmbrosiaShared"
        ),
        .testTarget(
            name: "AmbrosiaSharedTests",
            dependencies: ["AmbrosiaShared"]
        )
    ]
)
