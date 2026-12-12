// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Drop",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DropCore", targets: ["DropCore"]),
        .library(name: "DropUI", targets: ["DropUI"]),
        .executable(name: "drop", targets: ["drop"]),
        .executable(name: "DropApp", targets: ["DropApp"]),
    ],
    targets: [
        .target(name: "DropCore"),
        .executableTarget(name: "drop", dependencies: ["DropCore"]),
        .target(name: "DropUI", dependencies: ["DropCore"]),
        .executableTarget(name: "DropApp", dependencies: ["DropCore", "DropUI"]),
        .testTarget(name: "DropCoreTests", dependencies: ["DropCore"]),
        .testTarget(name: "DropUITests", dependencies: ["DropCore", "DropUI"]),
    ]
)
