// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SigningEngine",
    platforms: [.iOS(.v17)],
    products: [.library(name: "SigningEngine", targets: ["SigningEngine"])],
    dependencies: [.package(path: "../CoreDomain"), .package(path: "../CoreInfrastructure")],
    targets: [
        .target(name: "SigningEngine", path: "Sources", dependencies: [.product(name: "CoreDomain", package: "CoreDomain"), .product(name: "CoreInfrastructure", package: "CoreInfrastructure")]),
        .testTarget(name: "SigningEngineTests", path: "Tests", dependencies: ["SigningEngine"])
    ]
)
