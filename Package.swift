// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Lattice",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "LatticeCore", targets: ["LatticeCore"]),
        .library(name: "LatticeSystem", targets: ["LatticeSystem"]),
        .library(name: "LatticeOrchestrator", targets: ["LatticeOrchestrator"]),
        .executable(name: "LatticeApp", targets: ["LatticeApp"]),
    ],
    targets: [
        .target(
            name: "LatticeCore",
            dependencies: []
        ),
        .target(
            name: "LatticeSystem",
            dependencies: ["LatticeCore"]
        ),
        .target(
            name: "LatticeOrchestrator",
            dependencies: ["LatticeCore", "LatticeSystem"]
        ),
        .executableTarget(
            name: "LatticeApp",
            dependencies: ["LatticeCore", "LatticeSystem", "LatticeOrchestrator"]
        ),
        .testTarget(
            name: "LatticeCoreTests",
            dependencies: ["LatticeCore"]
        ),
        .testTarget(
            name: "LatticeSystemTests",
            dependencies: ["LatticeCore", "LatticeSystem"]
        ),
        .testTarget(
            name: "LatticeOrchestratorTests",
            dependencies: ["LatticeCore", "LatticeSystem", "LatticeOrchestrator"]
        ),
    ]
)
