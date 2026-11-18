//! Links lilv (the LV2 host library; `liblilv-dev` on Debian/Ubuntu).

fn main() {
    let ok = std::process::Command::new("pkg-config").args(["--exists", "lilv-0"]).status().is_ok_and(|s| s.success());
    if !ok {
        panic!("lilv is missing: install liblilv-dev (Debian/Ubuntu) or lilv-devel (Fedora)");
    }
    let libs = std::process::Command::new("pkg-config").args(["--libs-only-L", "lilv-0"]).output().unwrap();
    for dir in String::from_utf8_lossy(&libs.stdout).split_whitespace().filter_map(|f| f.strip_prefix("-L")) {
        println!("cargo:rustc-link-search=native={dir}");
    }
    println!("cargo:rustc-link-lib=lilv-0");
}
