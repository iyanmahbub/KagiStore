// swift-tools-version: 5.10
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
    ],
    targets: [
        .target(
            name: "KagiStoreKit",
            path: "Sources"
        ),
        .testTarget(
            name: "KagiStoreKitTests",
            dependencies: ["KagiStoreKit"],
            path: "Tests"
        ),
    ]
)
