// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

let package = Package(
    name: "CoreInfrastructure",
    platforms: [.iOS(.v17)],
    products: [.library(name: "CoreInfrastructure", targets: ["CoreInfrastructure"])],
    dependencies: [],
    targets: [
        .target(name: "CoreInfrastructure", dependencies: [], path: "Sources"),
        .testTarget(name: "CoreInfrastructureTests", dependencies: ["CoreInfrastructure"], path: "Tests")
    ]
)
