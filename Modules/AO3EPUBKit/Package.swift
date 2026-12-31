// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AO3EPUBKit",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "AO3EPUBKit",
            targets: ["AO3EPUBKit"]
        )
    ],
    dependencies: [
        .package(path: "../AmbrosiaShared"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.20")
    ],
    targets: [
        .target(
            name: "AO3EPUBKit",
            dependencies: [
                .product(name: "AmbrosiaShared", package: "AmbrosiaShared"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation")
            ]
        ),
        .testTarget(
            name: "AO3EPUBKitTests",
            dependencies: ["AO3EPUBKit"]
        )
    ]
)
