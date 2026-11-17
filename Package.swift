// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MultiStereo",
    platforms: [
        // Core Audio process taps (CATapDescription) require macOS 14.2.
        .macOS("14.2")
    ],
    targets: [
        // Platform-independent logic (routing, mixer, presets) – no Core Audio, hence testable.
        .target(
            name: "MultiStereoCore",
            path: "Sources/MultiStereoCore"
        ),
        .executableTarget(
            name: "MultiStereo",
            dependencies: ["MultiStereoCore"],
            path: "Sources/MultiStereo",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "MultiStereoCoreTests",
            dependencies: ["MultiStereoCore"],
            path: "Tests/MultiStereoCoreTests"
        ),
    ]
)
