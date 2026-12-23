// swift-tools-version: 6.0
//
//  Package.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
// KagiStoreKit — the core of KagiStore: models, networking, source feeds,
// archive handling, signing, sideloading, and the device layer.
//
// Subsystems sit directly under Sources/ (test suites directly under
// Tests/) with no nested target-name wrapper; the explicit path
// arguments below map the single target onto that flat layout.
import PackageDescription

let package = Package(
    name: "KagiStoreKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "KagiStoreKit", targets: ["KagiStoreKit"]),
        .executable(name: "DurableExtractionCrashHarness", targets: ["DurableExtractionCrashHarness"])
    ],
    dependencies: [
        // Links the bundled cryptographic framework for protected PKCS#12
        // export and the narrow C SRP integer-arithmetic boundary.
        .package(path: "Dependencies/OpenSSL")
    ],
    targets: [
        .target(
            name: "CPKCS12Fallback",
            dependencies: [.product(name: "OpenSSL", package: "OpenSSL")],
            path: "Sources/CPKCS12Fallback",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CSRP",
            dependencies: [.product(name: "OpenSSL", package: "OpenSSL")],
            path: "Sources/CSRP",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CCompression",
            path: "Sources/CCompression",
            publicHeadersPath: "include",
            linkerSettings: [.linkedLibrary("compression"), .linkedLibrary("z")]
        ),
        .target(
            name: "KagiStoreKit",
            dependencies: ["CCompression", "CPKCS12Fallback", "CSRP"],
            path: "Sources",
            exclude: ["CCompression", "CPKCS12Fallback", "CSRP"]
        ),
        .executableTarget(
            name: "DurableExtractionCrashHarness",
            dependencies: ["KagiStoreKit"],
            path: "Tools/DurableExtractionCrashHarness"
        ),
        .testTarget(
            name: "KagiStoreKitTests",
            dependencies: ["KagiStoreKit"],
            path: "Tests",
            resources: [.process("Certificates/Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
