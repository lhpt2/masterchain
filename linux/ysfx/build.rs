//! Builds ysfx (the JSFX host, git submodule ThirdParty/ysfx) without graphics, the way its
//! CMake files do for Linux.

use std::path::PathBuf;

const YSFX_SOURCES: &[&str] = &[
    "ysfx.cpp", "ysfx_config.cpp", "ysfx_midi.cpp", "ysfx_reader.cpp", "ysfx_parse.cpp",
    "ysfx_parse_menu.cpp", "ysfx_preset.cpp", "ysfx_audio_wav.cpp", "ysfx_audio_flac.cpp",
    "ysfx_utils.cpp", "ysfx_utils_fts.cpp", "ysfx_api_eel.cpp", "ysfx_gmem.cpp",
    "ysfx_api_reaper.cpp", "ysfx_api_file.cpp", "ysfx_api_gfx.cpp", "ysfx_eel_utils.cpp",
    "ysfx_preprocess.cpp",
];
const EEL_SOURCES: &[&str] = &[
    "nseel-caltab.c", "nseel-cfunc.c", "nseel-compiler.c", "nseel-eval.c", "nseel-lextab.c",
    "nseel-ram.c", "nseel-yylex.c",
];

fn main() {
    let root = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap()).join("../../ThirdParty/ysfx");
    if !root.join("sources/ysfx.cpp").exists() {
        panic!("ysfx is missing: run `git submodule update --init ThirdParty/ysfx` in the repository");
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
            ("YSFX_NO_GFX", None),
            ("_FILE_OFFSET_BITS", Some("64")),
        ] {
            build.define(name, value);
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
    cpp.compile("ysfx");

    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rustc-link-lib=dl");
    println!("cargo:rustc-link-lib=pthread");
}
