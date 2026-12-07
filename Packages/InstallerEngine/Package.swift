// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "InstallerEngine",
    platforms: [.iOS(.v17)],
    products: [.library(name: "InstallerEngine", targets: ["InstallerEngine"])],
    dependencies: [.package(path: "../CoreDomain"), .package(path: "../CoreInfrastructure")],
    targets: [
        .target(name: "InstallerEngine", path: "Sources", dependencies: [.product(name: "CoreDomain", package: "CoreDomain"), .product(name: "CoreInfrastructure", package: "CoreInfrastructure")]),
        .testTarget(name: "InstallerEngineTests", path: "Tests", dependencies: ["InstallerEngine"])
    ]
)
