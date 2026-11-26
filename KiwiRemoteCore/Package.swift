// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "KiwiRemoteCore",
    platforms: [
        .iOS("27.1"),
        .macOS(.v15),
    ],
    products: [
        .library(name: "KiwiRemoteCore", targets: ["KiwiRemoteCore"]),
    ],
    dependencies: [
        .package(path: "../KiwiKit"),
    ],
    targets: [
        .target(
            name: "KiwiRemoteCore",
            dependencies: [
                .product(name: "KiwiKit", package: "KiwiKit"),
            ],
            path: "Sources/KiwiRemoteCore"
        ),
        .testTarget(
            name: "KiwiRemoteCoreTests",
            dependencies: [
                "KiwiRemoteCore",
                .product(name: "KiwiKit", package: "KiwiKit"),
            ],
            path: "Tests/KiwiRemoteCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
