// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CoreInfrastructure",
    platforms: [.iOS(.v17)],
    products: [.library(name: "CoreInfrastructure", targets: ["CoreInfrastructure"])],
    dependencies: [],
    targets: [
        .target(name: "CoreInfrastructure", path: "Sources", dependencies: []),
        .testTarget(name: "CoreInfrastructureTests", path: "Tests", dependencies: ["CoreInfrastructure"])
    ]
)
