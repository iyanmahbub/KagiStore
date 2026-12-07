// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

let package = Package(
    name: "TweakEngine",
    platforms: [.iOS(.v17)],
    products: [.library(name: "TweakEngine", targets: ["TweakEngine"])],
    dependencies: [
        .package(path: "../CoreDomain"),
        .package(path: "../CoreInfrastructure")
    ],
    targets: [
        .target(
            name: "KagiSubstrateLoader",
            path: "SubstrateLoader",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include")
            ]
        ),
        .target(
            name: "TweakEngine",
            dependencies: [
                "KagiSubstrateLoader",
                .product(name: "CoreDomain", package: "CoreDomain"),
                .product(name: "CoreInfrastructure", package: "CoreInfrastructure")
            ],
            path: "Sources"
        ),
        .testTarget(
            name: "TweakEngineTests",
            dependencies: [
                "TweakEngine",
                .product(name: "CoreDomain", package: "CoreDomain"),
                .product(name: "CoreInfrastructure", package: "CoreInfrastructure")
            ],
            path: "Tests"
        )
    ]
)
