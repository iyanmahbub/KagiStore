// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

let package = Package(
    name: "SigningEngine",
    platforms: [.iOS(.v17)],
    products: [.library(name: "SigningEngine", targets: ["SigningEngine"])],
    dependencies: [.package(path: "../CoreDomain"), .package(path: "../CoreInfrastructure")],
    targets: [
        .target(name: "SigningEngine", dependencies: [.product(name: "CoreDomain", package: "CoreDomain"), .product(name: "CoreInfrastructure", package: "CoreInfrastructure")], path: "Sources"),
        .testTarget(name: "SigningEngineTests", dependencies: ["SigningEngine"], path: "Tests")
    ]
)
