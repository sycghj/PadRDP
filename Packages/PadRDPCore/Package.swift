// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "PadRDPCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "PadRDPCore",
            targets: ["PadRDPCore"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/steelbrain/RDPKit.git", exact: "0.11.0"),
    ],
    targets: [
        .target(
            name: "PadRDPCore",
            dependencies: [
                .product(name: "RDPKit", package: "RDPKit"),
            ]
        ),
        .testTarget(
            name: "PadRDPCoreTests",
            dependencies: ["PadRDPCore"]
        ),
    ]
)
