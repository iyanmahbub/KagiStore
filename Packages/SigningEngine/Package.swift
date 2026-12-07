// swift-tools-version: 6.0
// Copyright (c) KagiStore. All rights reserved.

import PackageDescription

let package = Package(
    name: "SigningEngine",
    platforms: [.iOS(.v17)],
    products: [.library(name: "SigningEngine", targets: ["SigningEngine"])],
    dependencies: [
        .package(path: "../CoreDomain"),
        .package(path: "../CoreInfrastructure"),
        .package(path: "../TweakEngine"),
        .package(url: "https://github.com/faroukbmiled/zsign.git", branch: "package")
    ],
    targets: [
        .target(
            name: "SigningEngine",
            dependencies: [
                .product(name: "CoreDomain", package: "CoreDomain"),
                .product(name: "CoreInfrastructure", package: "CoreInfrastructure"),
                .product(name: "TweakEngine", package: "TweakEngine"),
                .product(name: "Zsign", package: "zsign")
            ],
            path: "Sources"
        ),
        .testTarget(
            name: "SigningEngineTests",
            dependencies: [
                "SigningEngine",
                .product(name: "CoreDomain", package: "CoreDomain"),
                .product(name: "CoreInfrastructure", package: "CoreInfrastructure")
            ],
            path: "Tests"
        )
    ]
)
