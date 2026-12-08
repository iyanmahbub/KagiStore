// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

/// Strict concurrency is the package-wide baseline; every target opts in explicitly.
/// Declared before `Package` because manifests execute top-to-bottom.
let strictConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("StrictConcurrency"),
    .enableUpcomingFeature("ExistentialAny")
]

let package = Package(
    name: "KagiStoreCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "KagiStoreDomain", targets: ["KagiStoreDomain"]),
        .library(name: "CZstd", targets: ["CZstd"]),
        .library(name: "Archives", targets: ["KagiStoreArchives"]),
        .library(name: "MachO", targets: ["MachO"]),
        .library(name: "Signing", targets: ["Signing"]),
        .library(name: "Network", targets: ["Network"]),
        .library(name: "Storage", targets: ["Storage"])
    ],
    dependencies: [
        .package(url: "https://github.com/faroukbmiled/zsign.git", branch: "package")
    ],
    targets: [
        .target(
            name: "KagiStoreDomain",
            path: "Sources/Domain"
        ),
        .target(
            name: "CZstd",
            path: "Sources/CZstd",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include")
            ]
        ),
        // Keep Compression's Swift overlay out of the module graph to avoid its Foundation cycle.
        .target(
            name: "CCompression",
            path: "Sources/CCompression",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("Compression")
            ]
        ),
        .target(
            name: "Storage",
            dependencies: ["KagiStoreDomain"],
            path: "Sources/Storage",
            swiftSettings: strictConcurrency
        ),
        // Keep the module name package-qualified to avoid collisions with SDK modules.
        .target(
            name: "KagiStoreArchives",
            dependencies: ["CCompression", "KagiStoreDomain"],
            path: "Sources/Archives",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "MachO",
            dependencies: [
                "KagiStoreArchives",
                "CCompression",
                "CZstd",
                "KagiStoreDomain",
                "Storage"
            ],
            path: "Sources/MachO",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "Signing",
            dependencies: [
                "KagiStoreArchives",
                "MachO",
                "KagiStoreDomain",
                "Storage",
                .product(name: "Zsign", package: "zsign")
            ],
            path: "Sources/Signing",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "Network",
            dependencies: [
                "KagiStoreArchives",
                "MachO",
                "Signing",
                "KagiStoreDomain",
                "Storage"
            ],
            path: "Sources/Network",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ArchivesTests",
            dependencies: ["KagiStoreArchives"],
            path: "Tests/ArchivesTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "StorageTests",
            dependencies: ["Storage", "KagiStoreDomain"],
            path: "Tests/StorageTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "MachOTests",
            dependencies: ["MachO", "KagiStoreDomain", "Storage"],
            path: "Tests/MachOTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "SigningTests",
            dependencies: ["Signing", "MachO", "KagiStoreArchives", "KagiStoreDomain", "Storage"],
            path: "Tests/SigningTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "NetworkTests",
            dependencies: ["Network", "KagiStoreArchives", "Signing", "MachO", "KagiStoreDomain", "Storage"],
            path: "Tests/NetworkTests",
            swiftSettings: strictConcurrency
        )
    ],
    swiftLanguageModes: [.v6]
)

