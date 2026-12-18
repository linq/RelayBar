// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "RelayBar",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "RelayCore",
            targets: ["RelayCore"]
        ),
        .executable(
            name: "RelayBarApp",
            targets: ["RelayBarApp"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.76.0"),
    ],
    targets: [
        .target(
            name: "RelayCore",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
            ]
        ),
        .executableTarget(
            name: "RelayBarApp",
            dependencies: [
                "RelayCore",
            ]
        ),
        .testTarget(
            name: "RelayCoreTests",
            dependencies: [
                "RelayCore",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
            ]
        ),
        .testTarget(
            name: "RelayBarAppTests",
            dependencies: [
                "RelayBarApp",
                "RelayCore",
            ]
        ),
    ]
)
