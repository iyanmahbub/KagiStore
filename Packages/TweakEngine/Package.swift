// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TweakEngine",
    platforms: [.iOS(.v17)],
    products: [.library(name: "TweakEngine", targets: ["TweakEngine"])],
    dependencies: [.package(path: "../CoreDomain"), .package(path: "../CoreInfrastructure")],
    targets: [
        .target(name: "TweakEngine", path: "Sources", dependencies: [.product(name: "CoreDomain", package: "CoreDomain"), .product(name: "CoreInfrastructure", package: "CoreInfrastructure")]),
        .testTarget(name: "TweakEngineTests", path: "Tests", dependencies: ["TweakEngine"])
    ]
)
