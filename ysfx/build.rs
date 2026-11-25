//! Builds ysfx (the JSFX host, git submodule ThirdParty/ysfx) with LICE graphics, the way its
//! CMake files do: on Linux with headless SWELL (fonts through FreeType), on macOS with SWELL on
//! top of Cocoa (macOS fonts and menus) – the macOS app draws plugin windows with it.

use std::path::PathBuf;

const YSFX_SOURCES: &[&str] = &[
    "ysfx.cpp", "ysfx_config.cpp", "ysfx_midi.cpp", "ysfx_reader.cpp", "ysfx_parse.cpp",
    "ysfx_parse_menu.cpp", "ysfx_preset.cpp", "ysfx_audio_wav.cpp", "ysfx_audio_flac.cpp",
    "ysfx_utils.cpp", "ysfx_utils_fts.cpp", "ysfx_api_eel.cpp", "ysfx_gmem.cpp",
    "ysfx_api_reaper.cpp", "ysfx_api_file.cpp", "ysfx_api_gfx.cpp", "ysfx_eel_utils.cpp",
    "ysfx_preprocess.cpp",
];
/// Graphics: LICE draws …
const LICE_SOURCES: &[&str] = &[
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
];
/// … and SWELL provides the GDI calls: headless on Linux …
const SWELL_HEADLESS_SOURCES: &[&str] = &[
    "thirdparty/WDL/source/WDL/swell/swell-ini.cpp",
    "thirdparty/WDL/source/WDL/swell/swell.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-appstub-generic.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-dlg-generic.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-gdi-generic.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-gdi-lice.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-generic-headless.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-kb-generic.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-menu-generic.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-misc-generic.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-miscdlg-generic.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-modstub-generic.cpp",
    "thirdparty/WDL/source/WDL/swell/swell-wnd-generic.cpp",
];
/// … on top of Cocoa on macOS (Objective-C++, without ARC).
const SWELL_COCOA_CPP_SOURCES: &[&str] = &["thirdparty/WDL/source/WDL/swell/swell-ini.cpp", "thirdparty/WDL/source/WDL/swell/swell.cpp"];
const SWELL_COCOA_MM_SOURCES: &[&str] = &[
    "thirdparty/WDL/source/WDL/swell/swell-appstub.mm",
    "thirdparty/WDL/source/WDL/swell/swell-dlg.mm",
    "thirdparty/WDL/source/WDL/swell/swell-gdi.mm",
    "thirdparty/WDL/source/WDL/swell/swell-kb.mm",
    "thirdparty/WDL/source/WDL/swell/swell-menu.mm",
    "thirdparty/WDL/source/WDL/swell/swell-misc.mm",
    "thirdparty/WDL/source/WDL/swell/swell-miscdlg.mm",
    "thirdparty/WDL/source/WDL/swell/swell-modstub.mm",
    "thirdparty/WDL/source/WDL/swell/swell-wnd.mm",
];

/// Include directories of a system library, from pkg-config.
fn pkg_includes(name: &str) -> Vec<PathBuf> {
    let output = std::process::Command::new("pkg-config").args(["--cflags-only-I", name]).output();
    let text = output.map(|o| String::from_utf8_lossy(&o.stdout).into_owned()).unwrap_or_default();
    text.split_whitespace().filter_map(|f| f.strip_prefix("-I")).map(PathBuf::from).collect()
}

const EEL_SOURCES: &[&str] = &[
    "nseel-caltab.c", "nseel-cfunc.c", "nseel-compiler.c", "nseel-eval.c", "nseel-lextab.c",
    "nseel-ram.c", "nseel-yylex.c",
];

fn main() {
    let root = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap()).join("../ThirdParty/ysfx");
    if !root.join("sources/ysfx.cpp").exists() {
        panic!("ysfx is missing: run `git submodule update --init ThirdParty/ysfx` in the repository");
    }
    if !root.join("thirdparty/dr_libs/dr_wav.h").exists() {
        panic!(
            "ysfx's own submodule dr_libs is missing: run `git -C ThirdParty/ysfx submodule update --init thirdparty/dr_libs` in the repository"
        );
    }
    let wdl = root.join("thirdparty/WDL/source");
    let x86_64 = std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() == Ok("x86_64");
    let macos = std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos");

    let configure = |build: &mut cc::Build| {
        for dir in ["include", "sources", "thirdparty/WDL/source", "thirdparty/dr_libs", "thirdparty/json", "thirdparty/stb"] {
            build.include(root.join(dir));
        }
        for (name, value) in [
            ("WDL_FFT_REALSIZE", Some("8")),
            ("WDL_LINEPARSE_ATOF", Some("ysfx_wdl_atof")),
            ("NSEEL_ATOF", Some("ysfx_wdl_atof")),
            ("_FILE_OFFSET_BITS", Some("64")),
        ] {
            build.define(name, value);
        }
        if macos {
            // A unique prefix for SWELL's Objective-C classes, so they can't clash with other code.
            build.define("SWELL_APP_PREFIX", Some("MasterChainSWELL"));
        } else {
            for name in ["SWELL_LICE_GDI", "SWELL_FREETYPE", "SWELL_FONTCONFIG"] {
                build.define(name, None);
            }
            for dir in pkg_includes("freetype2").into_iter().chain(pkg_includes("fontconfig")) {
                build.include(dir);
            }
        }
        build.flag_if_supported("-fsigned-char").warnings(false).flag_if_supported("-w");
    };

    let mut c = cc::Build::new();
    configure(&mut c);
    c.file(wdl.join("WDL/fft.c"));
    for file in EEL_SOURCES {
        c.file(wdl.join("WDL/eel2").join(file));
    }
    if x86_64 {
        c.file(root.join("sources/eel2-gas/sources/asm-nseel-x64-sse.S"));
    } // other architectures: nseel-compiler.c includes the matching *-gcc.c itself
    c.compile("ysfx_eel2");

    let mut cpp = cc::Build::new();
    configure(&mut cpp);
    cpp.cpp(true).flag_if_supported("-std=c++17");
    for file in YSFX_SOURCES {
        cpp.file(root.join("sources").join(file));
    }
    for file in LICE_SOURCES {
        cpp.file(root.join(file));
    }
    let swell: &[&str] = if macos { SWELL_COCOA_CPP_SOURCES } else { SWELL_HEADLESS_SOURCES };
    for file in swell {
        cpp.file(root.join(file));
    }
    // MasterChain's own additions to ysfx (see cpp/mc_ysfx_ext.cpp).
    cpp.file(PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap()).join("cpp/mc_ysfx_ext.cpp"));
    cpp.compile("ysfx");

    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=cpp/mc_ysfx_ext.cpp");
    if macos {
        let mut objc = cc::Build::new();
        configure(&mut objc);
        objc.cpp(true).flag("-std=c++17").flag("-fno-objc-arc").flag("-ObjC++");
        for file in SWELL_COCOA_MM_SOURCES {
            objc.file(root.join(file));
        }
        objc.compile("ysfx_swell_cocoa");
        // A static library carries no link flags: the app links these itself (Package.swift).
        for framework in ["Cocoa", "Carbon", "Metal"] {
            println!("cargo:rustc-link-lib=framework={framework}");
        }
    } else {
        println!("cargo:rustc-link-lib=freetype");
        println!("cargo:rustc-link-lib=fontconfig");
        println!("cargo:rustc-link-lib=dl");
        println!("cargo:rustc-link-lib=pthread");
    }
}
