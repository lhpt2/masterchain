// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MultiStereo",
    platforms: [
        // Core Audio Process Taps (CATapDescription) gibt es ab macOS 14.2.
        .macOS("14.2")
    ],
    targets: [
        .executableTarget(
            name: "MultiStereo",
            path: "Sources/MultiStereo",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
            ]
        )
    ]
)
