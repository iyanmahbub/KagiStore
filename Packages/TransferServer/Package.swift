// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

let package = Package(
    name: "TransferServer",
    platforms: [.iOS(.v17)],
    products: [.library(name: "TransferServer", targets: ["TransferServer"])],
    dependencies: [.package(path: "../CoreDomain"), .package(path: "../CoreInfrastructure")],
    targets: [
        .target(name: "TransferServer", dependencies: [.product(name: "CoreDomain", package: "CoreDomain"), .product(name: "CoreInfrastructure", package: "CoreInfrastructure")], path: "Sources"),
        .testTarget(name: "TransferServerTests", dependencies: ["TransferServer"], path: "Tests")
    ]
)
