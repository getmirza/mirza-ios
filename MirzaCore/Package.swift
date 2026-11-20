// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MirzaCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "MirzaCore", targets: ["MirzaCore"]),
    ],
    targets: [
        .target(name: "MirzaCore"),
        .testTarget(name: "MirzaCoreTests", dependencies: ["MirzaCore"]),
    ]
)
