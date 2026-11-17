// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MasterChain",
    platforms: [
        // Core Audio process taps (CATapDescription) require macOS 14.2.
        .macOS("14.2")
    ],
    targets: [
        // Platform-independent logic (routing, mixer, presets) – no Core Audio, hence testable.
        .target(
            name: "MasterChainCore",
            path: "Sources/MasterChainCore"
        ),
        .executableTarget(
            name: "MasterChain",
            dependencies: ["MasterChainCore"],
            path: "Sources/MasterChain",
            // This branch's variant: only the built-in 10-band EQ, without the JSFX host
            // (no CYSFX module, see Features.swift).
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "MasterChainCoreTests",
            dependencies: ["MasterChainCore"],
            path: "Tests/MasterChainCoreTests"
        ),
    ]
)
