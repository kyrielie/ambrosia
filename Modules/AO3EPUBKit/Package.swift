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
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.20"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.13.6")
    ],
    targets: [
        .target(
            name: "AO3EPUBKit",
            dependencies: [
                .product(name: "AmbrosiaShared", package: "AmbrosiaShared"),
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "SwiftSoup", package: "SwiftSoup")
            ]
        ),
        .testTarget(
            name: "AO3EPUBKitTests",
            dependencies: ["AO3EPUBKit"]
        )
    ]
)
