// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PiTask",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "PiTaskCore",
            targets: ["PiTaskCore"]
        ),
        .library(
            name: "PiTaskDesignSystem",
            targets: ["PiTaskDesignSystem"]
        ),
        .executable(
            name: "pitask",
            targets: ["PiTaskCLI"]
        ),
        .executable(
            name: "PiTaskApp",
            targets: ["PiTaskApp"]
        ),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "PiTaskCore",
            path: "Sources/PiTaskCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .target(
            name: "PiTaskDesignSystem",
            dependencies: [
                "PiTaskCore",
            ],
            path: "Sources/PiTaskDesignSystem",
            resources: [
                .copy("Resources/Monaco"),
            ]
        ),
        .executableTarget(
            name: "PiTaskCLI",
            dependencies: [
                "PiTaskCore",
            ],
            path: "Sources/PiTaskCLI"
        ),
        .executableTarget(
            name: "PiTaskApp",
            dependencies: [
                "PiTaskCore",
                "PiTaskDesignSystem",
            ],
            path: "Sources/PiTaskApp",
            resources: [
                .copy("Resources"),
            ]
        ),
        .testTarget(
            name: "PiTaskCoreTests",
            dependencies: [
                "PiTaskCore",
                "PiTaskDesignSystem",
            ],
            path: "Tests/PiTaskCoreTests"
        ),
    ]
)
