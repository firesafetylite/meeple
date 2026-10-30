// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Meeple",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Meeple", targets: ["Meeple"]),
        .library(name: "MeepleCore", targets: ["MeepleCore"]),
    ],
    targets: [
        .target(name: "MeepleCore"),
        .executableTarget(name: "Meeple", dependencies: ["MeepleCore"]),
        .testTarget(name: "MeepleCoreTests", dependencies: ["MeepleCore"]),
    ]
)
