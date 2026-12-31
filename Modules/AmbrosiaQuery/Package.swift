// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AmbrosiaQuery",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "AmbrosiaQuery",
            targets: ["AmbrosiaQuery"]
        )
    ],
    targets: [
        .target(
            name: "AmbrosiaQuery"
        ),
        .testTarget(
            name: "AmbrosiaQueryTests",
            dependencies: ["AmbrosiaQuery"]
        )
    ]
)
