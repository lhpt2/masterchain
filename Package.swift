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
            // This branch's variant (Minimal): only the built-in 10-band EQ – no JSFX host
            // (no CYSFX module), and neither the JSFX code nor the rack is built (see Features.swift).
            exclude: [
                "JSFXNode.swift",
                "JSFXPresets.swift",
                "JSFXGraphicsView.swift",
                "JSFXViews.swift",
                "RackView.swift",
                "PluginBrowser.swift",
                "AUNode.swift",
                "AUViews.swift",
                "AUWindow.swift",
            ],
            swiftSettings: [.define("MINIMAL")],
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
