// swift-tools-version:5.9
import PackageDescription

/// What the Rust foundation's static library needs at link time (a static library carries no
/// link flags): ysfx is C++, and its SWELL draws with Cocoa.
let rustLinking: [LinkerSetting] = [
    // build/rust/libmasterchain.a, made by `make rust`.
    .unsafeFlags(["-L", Context.packageDirectory + "/build/rust"]),
    .linkedLibrary("masterchain"),
    .linkedLibrary("c++"),
    .linkedFramework("Cocoa"),
    .linkedFramework("Carbon"),
    .linkedFramework("Metal"),
]

let package = Package(
    name: "MasterChain",
    platforms: [
        // Core Audio process taps (CATapDescription) require macOS 14.2.
        .macOS("14.2")
    ],
    targets: [
        // The Rust foundation (crate masterchain-ffi, ffi/include/masterchain.h) with the JSFX
        // host ysfx: a C module whose library `make rust` builds (build/rust/libmasterchain.a) –
        // run it before `swift build`. (A C target rather than an xcframework: SwiftPM's build
        // systems all find its module.)
        .target(
            name: "MasterChainRust",
            path: "Sources/MasterChainRust",
            linkerSettings: rustLinking
        ),
        // Platform-independent logic (routing, mixer, presets) – no Core Audio, hence testable.
        .target(
            name: "MasterChainCore",
            path: "Sources/MasterChainCore"
        ),
        .executableTarget(
            name: "MasterChain",
            dependencies: ["MasterChainCore", "MasterChainRust"],
            path: "Sources/MasterChain",
            // This branch's variant (Full): JSFX plugins with graphics, Audio Units and CLAP
            // effects (see Features.swift).
            // JSFX: the JSFX host ysfx, built into the Rust foundation (with SWELL for Cocoa);
            // CLAP: the CLAP host of the Rust foundation (the same as on Linux).
            swiftSettings: [.define("JSFX"), .define("JSFX_GRAPHICS"), .define("AUDIO_UNITS"), .define("CLAP")],
            linkerSettings: rustLinking + [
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
        // The Rust foundation against the Swift code it replaces: same input, same output.
        .testTarget(
            name: "RustFoundationTests",
            dependencies: ["MasterChainCore", "MasterChainRust"],
            path: "Tests/RustFoundationTests",
            linkerSettings: rustLinking
        ),
    ]
)
