// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PauseFit",
    platforms: [.macOS(.v13), .iOS(.v16), .visionOS(.v1)],
    products: [
        .library(name: "PauseFit", targets: ["PauseFit"]),
        .executable(name: "pausefit", targets: ["pausefit-cli"])
    ],
    targets: [
        .target(name: "PauseFit"),
        .executableTarget(name: "pausefit-cli", dependencies: ["PauseFit"]),
        .testTarget(name: "PauseFitTests", dependencies: ["PauseFit"])
    ]
)
