// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

let package = Package(
    name: "CoreInfrastructure",
    platforms: [.iOS(.v17)],
    products: [.library(name: "CoreInfrastructure", targets: ["CoreInfrastructure"])],
    dependencies: [.package(name: "CoreDomain", path: "../CoreDomain")],
    targets: [
        .target(name: "CoreInfrastructure", dependencies: [.product(name: "CoreDomain", package: "CoreDomain")], path: "Sources"),
        .testTarget(name: "CoreInfrastructureTests", dependencies: ["CoreInfrastructure", .product(name: "CoreDomain", package: "CoreDomain")], path: "Tests")
    ]
)
