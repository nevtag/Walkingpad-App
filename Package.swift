// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "WalkingPadMac",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "WalkingPadMac", targets: ["WalkingPadMac"])
    ],
    targets: [
        .target(
            name: "WalkingPadCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "WalkingPadMac",
            dependencies: ["WalkingPadCore"]
        ),
        .testTarget(
            name: "WalkingPadCoreTests",
            dependencies: ["WalkingPadCore"]
        )
    ],
    swiftLanguageModes: [.v5]
)
