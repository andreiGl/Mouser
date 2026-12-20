// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Mouser",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(name: "MouserCore", targets: ["MouserCore"]),
        .library(name: "MouserPlatform", targets: ["MouserPlatform"]),
        .executable(name: "Mouser", targets: ["MouserApp"])
    ],
    targets: [
        .target(name: "MouserCore"),
        .target(
            name: "MouserPlatform",
            dependencies: ["MouserCore"]
        ),
        .target(
            name: "MouserAppSupport",
            dependencies: ["MouserCore", "MouserPlatform"],
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "MouserApp",
            dependencies: ["MouserAppSupport"]
        ),
        .testTarget(
            name: "MouserCoreTests",
            dependencies: ["MouserCore"]
        ),
        .testTarget(
            name: "MouserPlatformTests",
            dependencies: ["MouserPlatform"]
        ),
        .testTarget(
            name: "MouserAppSupportTests",
            dependencies: ["MouserAppSupport", "MouserCore", "MouserPlatform"]
        )
    ]
)
