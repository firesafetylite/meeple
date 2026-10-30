// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Meeple",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Meeple", targets: ["Meeple"]),
        .library(name: "MeepleCore", targets: ["MeepleCore"]),
        .library(name: "MeepleUI", targets: ["MeepleUI"]),
    ],
    dependencies: [
        // Official MCP Swift SDK, used for connectors.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1"),
    ],
    targets: [
        // Sparkle 2.10.1's official SPM xcframework, fetched + checksum-verified by
        // scripts/fetch-sparkle.sh (SPM's own artifact download hung on this Mac).
        .binaryTarget(name: "Sparkle", path: "Vendor/Sparkle/Sparkle.xcframework"),
        .target(name: "MeepleCore", dependencies: [.product(name: "MCP", package: "swift-sdk")]),
        // Shared SwiftUI pieces (meeple icons, bot settings, memory), testable and renderable to PNG.
        .target(name: "MeepleUI", dependencies: ["MeepleCore"]),
        .executableTarget(name: "Meeple", dependencies: ["MeepleCore", "MeepleUI", "Sparkle"]),
        .testTarget(name: "MeepleCoreTests", dependencies: ["MeepleCore", .product(name: "MCP", package: "swift-sdk")]),
        .testTarget(name: "MeepleUITests", dependencies: ["MeepleUI", "MeepleCore"]),
    ]
)
