// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MusaicCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MusaicCore", targets: ["MusaicCore"])],
    targets: [
        .target(name: "MusaicCore"),
        .testTarget(name: "MusaicCoreTests", dependencies: ["MusaicCore"])
    ]
)
