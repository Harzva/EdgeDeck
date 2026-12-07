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
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.4"),
    ],
    targets: [
        .target(
            name: "EdgeDeckCore",
            path: "Sources/EdgeDeckCore"
        ),
        .executableTarget(
            name: "EdgeDeck",
            dependencies: [
                "EdgeDeckCore",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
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
