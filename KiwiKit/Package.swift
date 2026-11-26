// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "KiwiKit",
    platforms: [
        .iOS("27.1"),
        .macOS(.v15),
    ],
    products: [
        .library(name: "KiwiKit", targets: ["KiwiKit"]),
        .executable(name: "kiwikit-probe", targets: ["KiwiProbe"]),
    ],
    targets: [
        .target(
            name: "KiwiKit",
            path: "Sources/KiwiKit"
        ),
        .executableTarget(
            name: "KiwiProbe",
            dependencies: ["KiwiKit"],
            path: "Sources/KiwiProbe"
        ),
        .testTarget(
            name: "KiwiKitTests",
            dependencies: ["KiwiKit"],
            path: "Tests/KiwiKitTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
