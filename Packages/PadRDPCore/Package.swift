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
        // Pinned 0.11.0 + local patches. Run bash Scripts/prepare-rdpkit.sh first.
        .package(path: "Vendor/RDPKit"),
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
            dependencies: [
                "PadRDPCore",
                .product(name: "RDPKit", package: "RDPKit"),
                .product(name: "RDPKitTesting", package: "RDPKit"),
            ]
        ),
    ]
)
