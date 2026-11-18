//! Builds ysfx (the JSFX host, git submodule ThirdParty/ysfx) with LICE graphics and headless SWELL,
//! the way its CMake files do for Linux.

use std::path::PathBuf;

const YSFX_SOURCES: &[&str] = &[
    "ysfx.cpp", "ysfx_config.cpp", "ysfx_midi.cpp", "ysfx_reader.cpp", "ysfx_parse.cpp",
    "ysfx_parse_menu.cpp", "ysfx_preset.cpp", "ysfx_audio_wav.cpp", "ysfx_audio_flac.cpp",
    "ysfx_utils.cpp", "ysfx_utils_fts.cpp", "ysfx_api_eel.cpp", "ysfx_gmem.cpp",
    "ysfx_api_reaper.cpp", "ysfx_api_file.cpp", "ysfx_api_gfx.cpp", "ysfx_eel_utils.cpp",
    "ysfx_preprocess.cpp",
];
/// Graphics: LICE draws, SWELL (headless, fonts through FreeType) provides the GDI calls.
const GFX_SOURCES: &[&str] = &[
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

    let configure = |build: &mut cc::Build| {
        for dir in ["include", "sources", "thirdparty/WDL/source", "thirdparty/dr_libs", "thirdparty/json", "thirdparty/stb"] {
            build.include(root.join(dir));
        }
        for (name, value) in [
            ("WDL_FFT_REALSIZE", Some("8")),
            ("WDL_LINEPARSE_ATOF", Some("ysfx_wdl_atof")),
            ("NSEEL_ATOF", Some("ysfx_wdl_atof")),
            ("SWELL_LICE_GDI", None),
            ("SWELL_FREETYPE", None),
            ("SWELL_FONTCONFIG", None),
            ("_FILE_OFFSET_BITS", Some("64")),
        ] {
            build.define(name, value);
        }
        for dir in pkg_includes("freetype2").into_iter().chain(pkg_includes("fontconfig")) {
            build.include(dir);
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
    for file in GFX_SOURCES {
        cpp.file(root.join(file));
    }
    cpp.compile("ysfx");

    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rustc-link-lib=freetype");
    println!("cargo:rustc-link-lib=fontconfig");
    println!("cargo:rustc-link-lib=dl");
    println!("cargo:rustc-link-lib=pthread");
}
