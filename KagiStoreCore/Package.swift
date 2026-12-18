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
        .library(name: "KagiFoundation", targets: ["KagiFoundation"]),
        .library(name: "SigningModels", targets: ["SigningModels"]),
        .library(name: "CoreSigner", targets: ["CoreSigner"]),
        .library(name: "NativeStandaloneSigner", targets: ["NativeStandaloneSigner"]),
        .library(name: "CZstd", targets: ["CZstd"]),
        .library(name: "Archives", targets: ["KagiStoreArchives"]),
        .library(name: "KagiStoreMachO", targets: ["KagiStoreMachO"]),
        .library(name: "Signing", targets: ["Signing"]),
        .library(name: "KagiStoreNetwork", targets: ["KagiStoreNetwork"]),
        .library(name: "Storage", targets: ["Storage"])
    ],
    dependencies: [
        // A locally vendored XCFramework keeps signing builds self-contained and reproducible.
        .package(path: "../Dependencies/OpenSSL")
    ],
    targets: [
        .target(
            name: "KagiFoundation",
            path: "Sources/KagiFoundation"
        ),
        .target(
            name: "SigningModels",
            dependencies: ["KagiFoundation", "Storage"],
            path: "Sources/Native/Optimization",
            exclude: [
                "AppCloner.swift",
                "BatchSigningCoordinator.swift",
                "IPASlimmer.swift",
                "IPAStudioAnalyzer.swift",
                "IPAStudioDiffer.swift",
                "PreSignValidator+ExtensionAudit.swift",
                "PreSignValidator+MainAudit.swift",
                "PreSignValidator.swift",
                "SigningDurationEstimator.swift",
                "UDIDMatcher.swift"
            ],
            sources: ["SigningModels.swift"],
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "KagiCoreC",
            path: "Sources/KagiCoreC",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .define("_GNU_SOURCE", to: "1")
            ],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("compression"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "CoreSigner",
            dependencies: ["KagiCoreC", "KagiFoundation", "SigningModels"],
            path: "Sources/Core",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "KagiNativeSignC",
            path: "Sources/KagiNativeSignC",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .define("_GNU_SOURCE", to: "1")
            ],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("compression"),
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "NativeStandaloneSigner",
            dependencies: ["KagiNativeSignC"],
            path: "Sources/Native/Standalone",
            swiftSettings: strictConcurrency,
            linkerSettings: [.linkedFramework("Security")]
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
                .linkedLibrary("compression")
            ]
        ),
        .target(
            name: "CPKCS12Fallback",
            dependencies: [.product(name: "OpenSSL", package: "OpenSSL")],
            path: "Sources/CPKCS12Fallback",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CZsignEngineNative",
            dependencies: [
                .product(name: "OpenSSL", package: "OpenSSL")
            ],
            path: "Sources/Standard/Native",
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
                .linkedLibrary("c++"),
                .linkedFramework("Foundation"),
                .linkedFramework("OpenSSL")
            ]
        ),
        .target(
            name: "CZsignEngine",
            dependencies: ["CZsignEngineNative"],
            path: "Sources/Standard/Swift",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "CNativeSigner",
            path: "Sources/CNativeSigner",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "Storage",
            dependencies: ["KagiFoundation"],
            path: "Sources/Storage",
            swiftSettings: strictConcurrency
        ),
        // Keep the module name package-qualified to avoid collisions with SDK modules.
        .target(
            name: "KagiStoreArchives",
            dependencies: ["CCompression", "KagiFoundation"],
            path: "Sources/Archives",
            swiftSettings: strictConcurrency
        ),
        // Keep the module name package-qualified to avoid collisions with SDK modules.
        .target(
            name: "KagiStoreMachO",
            dependencies: [
                "KagiStoreArchives",
                "CCompression",
                "CZstd",
                "KagiFoundation",
                "Storage"
            ],
            path: "Sources/MachO",
            swiftSettings: strictConcurrency
        ),
        .target(
            name: "Signing",
            dependencies: [
                "KagiStoreArchives",
                "KagiStoreMachO",
                "KagiFoundation",
                "Storage",
                "SigningModels",
                "KagiNativeSignC",
                "CZsignEngine",
                "CNativeSigner",
                "CPKCS12Fallback",
                .product(name: "OpenSSL", package: "OpenSSL")
            ],
            path: "Sources/Native",
            exclude: ["Standalone", "Optimization/SigningModels.swift"],
            swiftSettings: strictConcurrency
        ),
        // Keep Apple's `Network` framework unambiguous inside this package target.
        .target(
            name: "KagiStoreNetwork",
            dependencies: [
                "KagiStoreArchives",
                "KagiStoreMachO",
                "Signing",
                "KagiFoundation",
                "Storage"
            ],
            path: "Sources/Network",
            resources: [.process("Resources")],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "ArchivesTests",
            dependencies: ["KagiStoreArchives", "KagiStoreMachO", "CCompression"],
            path: "Tests/ArchivesTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "StorageTests",
            dependencies: ["Storage", "Signing", "KagiFoundation"],
            path: "Tests/StorageTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "MachOTests",
            dependencies: ["KagiStoreMachO", "KagiStoreArchives", "KagiFoundation", "Storage"],
            path: "Tests/MachOTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "SigningTests",
            dependencies: ["Signing", "SigningModels", "KagiStoreMachO", "KagiStoreArchives", "KagiFoundation", "Storage"],
            path: "Tests/SigningTests",
            resources: [.process("Fixtures")],
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "CoreSignerTests",
            dependencies: ["CoreSigner", "KagiCoreC", "Signing", "SigningModels", "KagiStoreArchives", "KagiFoundation"],
            path: "Tests/CoreSignerTests",
            swiftSettings: strictConcurrency
        ),
        .testTarget(
            name: "NetworkTests",
            dependencies: [
                "KagiStoreNetwork", "KagiStoreArchives", "Signing", "KagiStoreMachO", "KagiFoundation", "Storage"
            ],
            path: "Tests/NetworkTests",
            swiftSettings: strictConcurrency
        )
    ],
    swiftLanguageModes: [.v6]
)
