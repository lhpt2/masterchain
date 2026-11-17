// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MultiStereo",
    platforms: [
        // Core Audio Process Taps (CATapDescription) gibt es ab macOS 14.2.
        .macOS("14.2")
    ],
    targets: [
        // Plattformunabhängige Logik (Routing, Mixer, Vorlagen) – ohne Core Audio, daher testbar.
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
