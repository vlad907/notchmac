// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Perch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Perch", targets: ["Perch"]),
        .library(name: "PerchKit", targets: ["PerchKit"]),
    ],
    targets: [
        // All app logic and UI. Kept as a library so it is unit-testable.
        .target(name: "PerchKit"),
        // Thin entry point only.
        .executableTarget(name: "Perch", dependencies: ["PerchKit"]),
        .testTarget(name: "PerchKitTests", dependencies: ["PerchKit"]),
    ]
)
