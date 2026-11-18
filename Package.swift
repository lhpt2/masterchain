// swift-tools-version:5.9
import PackageDescription

/// Settings for building ysfx (JSFX host, https://github.com/JoepVanlier/ysfx) without its
/// graphics and plugin parts. Mirrors the library targets in its CMake files.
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
    ("YSFX_NO_GFX", nil),
    ("_FILE_OFFSET_BITS", "64"),
]
// WDL expects a signed char (unsigned by default on ARM); -w silences warnings in third-party code.
let ysfxFlags = ["-fsigned-char", "-w"]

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
            ],
            publicHeadersPath: "include",
            cSettings: ysfxCSettings,
            cxxSettings: ysfxCXXSettings
        ),
        .executableTarget(
            name: "MasterChain",
            dependencies: ["MasterChainCore", "CYSFX"],
            path: "Sources/MasterChain",
<<<<<<< HEAD
            // This branch's variant (Basic): JSFX plugins without their graphics – no
            // JSFX_GRAPHICS, and the graphics code isn't built (see Features.swift).
            exclude: ["JSFXGraphicsView.swift", "AUNode.swift", "AUViews.swift", "AUWindow.swift"],
=======
            // This branch's variant (Graphics): JSFX plugins with graphics, no Audio Units
            // (see Features.swift).
            exclude: ["AUNode.swift", "AUViews.swift", "AUWindow.swift"],
            swiftSettings: [.define("JSFX_GRAPHICS")],
>>>>>>> jsfx-graphics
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
    ],
    cxxLanguageStandard: .cxx17
)
