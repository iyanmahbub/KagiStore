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
        // Shared by the native signer and the Apple ID cryptographic workflows.
        .package(url: "https://github.com/krzyzanowskim/OpenSSL", from: "3.3.3001")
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
            name: "CZsignEngineNative",
            dependencies: [
                .product(name: "OpenSSL", package: "OpenSSL")
            ],
            path: "Sources/CZsignEngine/Native",
            sources: [
                "src/archo.cpp",
                "src/bundle.cpp",
                "src/macho.cpp",
                "src/openssl.cpp",
                "src/signing.cpp",
                "src/common/base64.cpp",
                "src/common/fs.cpp",
                "src/common/json.cpp",
                "src/common/log.cpp",
                "src/common/sha.cpp",
                "src/common/timer.cpp",
                "src/common/util.cpp",
                "swift/utils.mm",
                "swift/zsign.mm"
            ],
            publicHeadersPath: "src/include",
            cxxSettings: [
                .headerSearchPath("src"),
                .headerSearchPath("src/common"),
                .unsafeFlags(["-std=c++17"])
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("OpenSSL")
            ]
        ),
        .target(
            name: "CZsignEngine",
            dependencies: ["CZsignEngineNative"],
            path: "Sources/CZsignEngine/Swift",
            swiftSettings: strictConcurrency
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
                "CZsignEngine",
                .product(name: "OpenSSL", package: "OpenSSL")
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
            resources: [.process("Resources")],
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

