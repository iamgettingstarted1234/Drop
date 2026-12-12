// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Ringdrop",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RingdropCore", targets: ["RingdropCore"]),
        .executable(name: "ringdrop", targets: ["ringdrop"]),
        .executable(name: "RingdropApp", targets: ["RingdropApp"]),
    ],
    targets: [
        .target(name: "RingdropCore"),
        .executableTarget(name: "ringdrop", dependencies: ["RingdropCore"]),
        .executableTarget(name: "RingdropApp", dependencies: ["RingdropCore"]),
        .testTarget(name: "RingdropCoreTests", dependencies: ["RingdropCore"]),
    ]
)
