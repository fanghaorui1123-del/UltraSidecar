// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UltraSidecarMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "UltraSidecarCore", targets: ["UltraSidecarCore"]),
        .executable(name: "UltraSidecarMac", targets: ["UltraSidecarMac"]),
        .executable(name: "UltraSidecarCLI", targets: ["UltraSidecarCLI"]),
        .executable(name: "UltraSidecarSelfTest", targets: ["UltraSidecarSelfTest"])
    ],
    targets: [
        .target(
            name: "UltraSidecarCore",
            path: "Sources/UltraSidecarCore"
        ),
        .executableTarget(
            name: "UltraSidecarMac",
            dependencies: ["UltraSidecarCore"],
            path: "Sources/UltraSidecarMac"
        ),
        .executableTarget(
            name: "UltraSidecarCLI",
            dependencies: ["UltraSidecarCore"],
            path: "Sources/UltraSidecarCLI"
        ),
        .executableTarget(
            name: "UltraSidecarSelfTest",
            dependencies: ["UltraSidecarCore"],
            path: "Sources/UltraSidecarSelfTest"
        )
    ]
)
