// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShengCompanion",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "ShengCompanion", targets: ["ShengCompanion"]),
        .library(name: "ShengCompanionKit", targets: ["ShengCompanionKit"])
    ],
    targets: [
        .target(
            name: "ShengCompanionKit",
            path: "Sources/ShengCompanionKit",
            resources: [
                .copy("Resources")
            ]
        ),
        .executableTarget(
            name: "ShengCompanion",
            dependencies: ["ShengCompanionKit"],
            path: "Sources/ShengCompanion"
        ),
        .testTarget(
            name: "ShengCompanionTests",
            dependencies: ["ShengCompanionKit"],
            path: "Tests/ShengCompanionTests"
        )
    ]
)