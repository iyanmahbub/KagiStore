// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

let package = Package(
    name: "InstallerEngine",
    platforms: [.iOS(.v17)],
    products: [.library(name: "InstallerEngine", targets: ["InstallerEngine"])],
    dependencies: [.package(path: "../CoreDomain"), .package(path: "../CoreInfrastructure")],
    targets: [
        .target(name: "InstallerEngine", dependencies: [.product(name: "CoreDomain", package: "CoreDomain"), .product(name: "CoreInfrastructure", package: "CoreInfrastructure")], path: "Sources"),
        .testTarget(name: "InstallerEngineTests", dependencies: ["InstallerEngine"], path: "Tests")
    ]
)
