// swift-tools-version:5.9
import PackageDescription

/// Settings for building ysfx (JSFX host, https://github.com/JoepVanlier/ysfx) with graphics
/// (LICE + SWELL for Cocoa), without its plugin parts. Mirrors the library targets in its
/// CMake files for Apple platforms.
let ysfxHeaderPaths = [
    "include",
    "sources",
    "thirdparty/WDL/source",
    "thirdparty/dr_libs",
    "thirdparty/json",
    "thirdparty/stb",
]
let ysfxDefines: [(String, String?)] = [
    ("WDL_FFT_REALSIZE", "8"),
    ("WDL_LINEPARSE_ATOF", "ysfx_wdl_atof"),
    ("NSEEL_ATOF", "ysfx_wdl_atof"),
    // Unique prefix for SWELL's Objective-C classes, so they can't clash with other code.
    ("SWELL_APP_PREFIX", "MasterChainSWELL"),
    ("_FILE_OFFSET_BITS", "64"),
]
// WDL expects a signed char (unsigned by default on ARM); SWELL uses manual reference counting
// (no ARC); -w silences warnings in third-party code.
let ysfxFlags = ["-fsigned-char", "-fno-objc-arc", "-w"]

let ysfxCSettings: [CSetting] = ysfxHeaderPaths.map { .headerSearchPath($0) }
    + ysfxDefines.map { .define($0.0, to: $0.1) }
    + [.unsafeFlags(ysfxFlags)]
let ysfxCXXSettings: [CXXSetting] = ysfxHeaderPaths.map { .headerSearchPath($0) }
    + ysfxDefines.map { .define($0.0, to: $0.1) }
    + [.unsafeFlags(ysfxFlags)]

let package = Package(
    name: "MasterChain",
    platforms: [
        // Core Audio process taps (CATapDescription) require macOS 14.2.
        .macOS("14.2")
    ],
    targets: [
        // The Rust foundation (crate masterchain-ffi, ffi/include/masterchain.h), built by
        // build-rust.sh – run it before `swift build`.
        .binaryTarget(
            name: "MasterChainRust",
            path: "build/MasterChainRust.xcframework"
        ),
        // Platform-independent logic (routing, mixer, presets) – no Core Audio, hence testable.
        .target(
            name: "MasterChainCore",
            path: "Sources/MasterChainCore"
        ),
        // JSFX host library (git submodule, see README).
        .target(
            name: "CYSFX",
            path: "ThirdParty/ysfx",
            sources: [
                "sources/ysfx.cpp",
                "sources/ysfx_config.cpp",
                "sources/ysfx_midi.cpp",
                "sources/ysfx_reader.cpp",
                "sources/ysfx_parse.cpp",
                "sources/ysfx_parse_menu.cpp",
                "sources/ysfx_preset.cpp",
                "sources/ysfx_audio_wav.cpp",
                "sources/ysfx_audio_flac.cpp",
                "sources/ysfx_utils.cpp",
                "sources/ysfx_utils_fts.cpp",
                "sources/ysfx_api_eel.cpp",
                "sources/ysfx_gmem.cpp",
                "sources/ysfx_api_reaper.cpp",
                "sources/ysfx_api_file.cpp",
                "sources/ysfx_api_gfx.cpp",
                "sources/ysfx_eel_utils.cpp",
                "sources/ysfx_preprocess.cpp",
                "sources/eel2-gas/sources/asm-nseel-x64-sse.S",
                "thirdparty/WDL/source/WDL/fft.c",
                "thirdparty/WDL/source/WDL/eel2/nseel-caltab.c",
                "thirdparty/WDL/source/WDL/eel2/nseel-cfunc.c",
                "thirdparty/WDL/source/WDL/eel2/nseel-compiler.c",
                "thirdparty/WDL/source/WDL/eel2/nseel-eval.c",
                "thirdparty/WDL/source/WDL/eel2/nseel-lextab.c",
                "thirdparty/WDL/source/WDL/eel2/nseel-ram.c",
                "thirdparty/WDL/source/WDL/eel2/nseel-yylex.c",
                // Graphics: LICE (drawing) …
                "thirdparty/WDL/source/WDL/lice/lice.cpp",
                "thirdparty/WDL/source/WDL/lice/lice_arc.cpp",
                "thirdparty/WDL/source/WDL/lice/lice_colorspace.cpp",
                "thirdparty/WDL/source/WDL/lice/lice_image.cpp",
                "thirdparty/WDL/source/WDL/lice/lice_line.cpp",
                "thirdparty/WDL/source/WDL/lice/lice_palette.cpp",
                "thirdparty/WDL/source/WDL/lice/lice_texgen.cpp",
                "thirdparty/WDL/source/WDL/lice/lice_text.cpp",
                "thirdparty/WDL/source/WDL/lice/lice_textnew.cpp",
                "sources/lice_stb/lice_stb_loaders.cpp",
                "sources/lice_stb/lice_stb_bmp.cpp",
                "sources/lice_stb/lice_stb_gif.cpp",
                "sources/lice_stb/lice_stb_jpg.cpp",
                "sources/lice_stb/lice_stb_png.cpp",
                "sources/lice_stb/lice_stb_write.cpp",
                // … and SWELL (fonts, text and GDI on top of Cocoa).
                "thirdparty/WDL/source/WDL/swell/swell-ini.cpp",
                "thirdparty/WDL/source/WDL/swell/swell.cpp",
                "thirdparty/WDL/source/WDL/swell/swell-appstub.mm",
                "thirdparty/WDL/source/WDL/swell/swell-dlg.mm",
                "thirdparty/WDL/source/WDL/swell/swell-gdi.mm",
                "thirdparty/WDL/source/WDL/swell/swell-kb.mm",
                "thirdparty/WDL/source/WDL/swell/swell-menu.mm",
                "thirdparty/WDL/source/WDL/swell/swell-misc.mm",
                "thirdparty/WDL/source/WDL/swell/swell-miscdlg.mm",
                "thirdparty/WDL/source/WDL/swell/swell-modstub.mm",
                "thirdparty/WDL/source/WDL/swell/swell-wnd.mm",
            ],
            publicHeadersPath: "include",
            cSettings: ysfxCSettings,
            cxxSettings: ysfxCXXSettings,
            linkerSettings: [
                .linkedFramework("Cocoa"),
                .linkedFramework("Carbon"),
                .linkedFramework("Metal"),
            ]
        ),
        .executableTarget(
            name: "MasterChain",
            dependencies: ["MasterChainCore", "CYSFX", "MasterChainRust"],
            path: "Sources/MasterChain",
            // This branch's variant (Full): JSFX plugins with graphics and Audio Units
            // (see Features.swift).
            swiftSettings: [.define("JSFX_GRAPHICS"), .define("AUDIO_UNITS")],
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
        // The Rust foundation against the Swift code it replaces: same input, same output.
        .testTarget(
            name: "RustFoundationTests",
            dependencies: ["MasterChainCore", "MasterChainRust"],
            path: "Tests/RustFoundationTests"
        ),
    ],
    cxxLanguageStandard: .cxx17
)
