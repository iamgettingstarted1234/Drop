// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Ringdrop",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RingdropCore", targets: ["RingdropCore"]),
        .library(name: "RingdropUI", targets: ["RingdropUI"]),
        .executable(name: "ringdrop", targets: ["ringdrop"]),
        .executable(name: "RingdropApp", targets: ["RingdropApp"]),
    ],
    targets: [
        .target(name: "RingdropCore"),
        .executableTarget(name: "ringdrop", dependencies: ["RingdropCore"]),
        .target(name: "RingdropUI", dependencies: ["RingdropCore"]),
        .executableTarget(name: "RingdropApp", dependencies: ["RingdropCore", "RingdropUI"]),
        .testTarget(name: "RingdropCoreTests", dependencies: ["RingdropCore"]),
        .testTarget(name: "RingdropUITests", dependencies: ["RingdropCore", "RingdropUI"]),
    ]
)
