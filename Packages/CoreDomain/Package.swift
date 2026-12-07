// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

let package = Package(
    name: "CoreDomain",
    platforms: [.iOS(.v17)],
    products: [.library(name: "CoreDomain", targets: ["CoreDomain"])],
    dependencies: [],
    targets: [
        .target(name: "CoreDomain", dependencies: [], path: "Sources"),
        .testTarget(name: "CoreDomainTests", dependencies: ["CoreDomain"], path: "Tests")
    ]
)
