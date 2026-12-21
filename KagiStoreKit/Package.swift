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
        .library(name: "KagiStoreKit", targets: ["KagiStoreKit"])
    ],
    dependencies: [
        // Reuses the repository's first-party vendored OpenSSL XCFramework
        // for PKCS#12 re-protection and the narrow C SRP BIGNUM boundary.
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
            linkerSettings: [.linkedLibrary("compression")]
        ),
        .target(
            name: "KagiStoreKit",
            dependencies: ["CCompression", "CPKCS12Fallback", "CSRP"],
            path: "Sources",
            exclude: ["CCompression", "CPKCS12Fallback", "CSRP"]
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
