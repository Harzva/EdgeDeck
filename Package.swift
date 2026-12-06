// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EdgeDeck",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "EdgeDeckCore",
            targets: ["EdgeDeckCore"]
        ),
        .executable(
            name: "EdgeDeck",
            targets: ["EdgeDeck"]
        ),
    ],
    targets: [
        .target(
            name: "EdgeDeckCore",
            path: "Sources/EdgeDeckCore"
        ),
        .executableTarget(
            name: "EdgeDeck",
            dependencies: ["EdgeDeckCore"],
            path: "Sources/EdgeDeck"
        ),
        .testTarget(
            name: "EdgeDeckCoreTests",
            dependencies: ["EdgeDeckCore"],
            path: "Tests/EdgeDeckCoreTests"
        ),
        .testTarget(
            name: "EdgeDeckTests",
            dependencies: ["EdgeDeck", "EdgeDeckCore"],
            path: "Tests/EdgeDeckTests"
        ),
    ]
)
