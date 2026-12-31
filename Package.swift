// swift-tools-version:5.9
import Foundation
import PackageDescription

/// The edition built (`make EDITION=…`, else the full one): what it includes, in `Features.swift`.
/// - `full`: everything – JSFX with graphics, Audio Units, CLAP, own streams, multichannel.
/// - `basic`: JSFX with graphics and Audio Units; no CLAP, no own streams (separate clock
///   interface), no multichannel.
/// - `minimal`: only the menu bar – everything that plays (one fixed stereo sum) onto the
///   outputs, the built-in EQ as the only effect; no mixes, no other windows (`MINIMAL`).
/// Single parts switch on or off on top of it (`make JSFX=0 CLAP=1 …`, environment
/// `MASTERCHAIN_<PART>` = 1/0): `JSFX`, `AUDIO_UNITS`, `CLAP`, `OWN_STREAMS` (own streams per
/// interface, the extra clock via separate taps), `MULTICHANNEL` (mixes and sources with more
/// than two channels). The Rust library must be built with the same (`make` does that).
let environment = ProcessInfo.processInfo.environment
let edition = environment["MASTERCHAIN_EDITION"] ?? "full"
func part(_ name: String, _ byDefault: Bool) -> Bool {
    environment["MASTERCHAIN_" + name].map { $0 == "1" } ?? byDefault
}
let jsfx = part("JSFX", true)
let parts: [(name: String, on: Bool)] = [
    ("JSFX", jsfx),
    ("AUDIO_UNITS", part("AUDIO_UNITS", edition != "minimal")),
    ("CLAP", part("CLAP", edition == "full")),
    ("OWN_STREAMS", part("OWN_STREAMS", edition == "full")),
    ("MULTICHANNEL", part("MULTICHANNEL", edition == "full")),
    ("MINIMAL", edition == "minimal"),
]
let on = Set(parts.filter(\.on).map(\.name))
let editionDefines: [SwiftSetting] = parts.filter(\.on).map { .define($0.name) }
let editionExcludes: [String] =
    (on.contains("AUDIO_UNITS") ? [] : ["Plugins/AUViews.swift", "Plugins/AUWindow.swift"])
    + (on.contains("JSFX") && !on.contains("MINIMAL") ? [] : ["Plugins/JSFXGraphicsView.swift"])

/// What the Rust foundation's static library needs at link time (a static library carries no
/// link flags): ysfx is C++, and its SWELL draws with Cocoa.
let rustLinking: [LinkerSetting] = [
    // build/rust/libmasterchain.a, made by `make rust`.
    .unsafeFlags(["-L", Context.packageDirectory + "/build/rust"]),
    .linkedLibrary("masterchain"),
    .linkedFramework("Cocoa"),
] + (jsfx ? [.linkedLibrary("c++"), .linkedFramework("Carbon"), .linkedFramework("Metal")] : [])

let package = Package(
    name: "MasterChain",
    platforms: [
        // Core Audio process taps (CATapDescription) require macOS 14.2.
        .macOS("14.2"),
    ],
    targets: [
        // The Rust foundation (crate masterchain-ffi, ffi/include/masterchain.h) with the JSFX
        // host ysfx: a C module whose library `make rust` builds (build/rust/libmasterchain.a) –
        // run it before `swift build`. (A C target rather than an xcframework: SwiftPM's build
        // systems all find its module.)
        .target(
            name: "MasterChainRust",
            path: "Sources/MasterChainRust",
            linkerSettings: rustLinking,
        ),
        // Platform-independent logic (routing, mixer, presets) – no Core Audio, hence testable.
        // File formats the Rust foundation has come from it (REAPER preset libraries so far).
        .target(
            name: "MasterChainCore",
            dependencies: ["MasterChainRust"],
            path: "Sources/MasterChainCore",
            swiftSettings: editionDefines,
        ),
        // What every part of the app uses: the settings' keys and their storage, the app's
        // folders, the log, following the model from AppKit code, the main thread.
        .target(
            name: "MasterChainFoundation",
            path: "Sources/MasterChainFoundation",
        ),
        // Core Audio: the devices, the router (taps, aggregate, IOProc), the effect chains'
        // engine, hardware volume and delays – no UI.
        .target(
            name: "MasterChainAudio",
            dependencies: ["MasterChainFoundation", "MasterChainCore", "MasterChainRust"],
            path: "Sources/MasterChainAudio",
            exclude: on.contains("OWN_STREAMS") ? [] : ["InterfaceStreams.swift"],
            swiftSettings: editionDefines,
        ),
        // The program logic: the model (`RouterModel` and its state), the services (settings file,
        // remote control, shortcuts, dialogs) and the plugin hosts' nodes and presets – no window
        // or view of the app; it opens them through `AppUI`.
        .target(
            name: "MasterChainModel",
            dependencies: ["MasterChainAudio", "MasterChainFoundation", "MasterChainCore", "MasterChainRust"],
            path: "Sources/MasterChainModel",
            exclude: on.contains("AUDIO_UNITS") ? [] : ["Plugins/AUNode.swift"],
            swiftSettings: editionDefines,
        ),
        .executableTarget(
            name: "MasterChain",
            dependencies: ["MasterChainModel", "MasterChainAudio", "MasterChainFoundation", "MasterChainCore", "MasterChainRust"],
            path: "Sources/MasterChain",
            // The edition's parts (see `edition` above). JSFX: the JSFX host ysfx, built into the
            // Rust foundation (with SWELL for Cocoa).
            exclude: editionExcludes,
            swiftSettings: editionDefines,
            linkerSettings: rustLinking + [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("CoreMIDI"),
            ],
        ),
        .testTarget(
            name: "MasterChainCoreTests",
            dependencies: ["MasterChainCore"],
            path: "Tests/MasterChainCoreTests",
            linkerSettings: rustLinking,
        ),
        // The Rust foundation against the Swift code it replaces: same input, same output.
        .testTarget(
            name: "RustFoundationTests",
            dependencies: ["MasterChainCore", "MasterChainRust"],
            path: "Tests/RustFoundationTests",
            linkerSettings: rustLinking,
        ),
    ],
)
