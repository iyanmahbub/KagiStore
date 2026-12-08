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
    platforms: [.iOS(.v17), .macOS(.v10_15)],
    products: [
        .library(name: "KagiStoreDomain", targets: ["KagiStoreDomain"]),
        .library(name: "CZstd", targets: ["CZstd"]),
        .library(name: "Archives", targets: ["Archives"]),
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
        .target(
            name: "Storage",
            dependencies: ["KagiStoreDomain"],
            path: "Sources/Storage",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "Archives",
            dependencies: ["KagiStoreDomain"],
            path: "Sources/Archives",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "MachO",
            dependencies: [
                "Archives",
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
                "Archives",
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
                "Archives",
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
            dependencies: ["Archives"],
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
            dependencies: ["Signing", "MachO", "Archives", "KagiStoreDomain", "Storage"],
            path: "Tests/SigningTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "NetworkTests",
            dependencies: ["Network", "Archives", "Signing", "MachO", "KagiStoreDomain", "Storage"],
            path: "Tests/NetworkTests",
            swiftSettings: strictConcurrency
        )
    ],
    swiftLanguageModes: [.v6]
)

