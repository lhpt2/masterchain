//! Turns preset libraries of your own presets (`.rpl`, as earlier MasterChain versions saved
//! them: one per plugin, named after its file) into REAPER's preset files
//! (`js-<plugin>.ini`) – what MasterChain and REAPER use for your presets now. The plugins' own
//! data goes along.
//!
//! Usage: `masterchain-convert presets [--to <folder>] [--effects <folder>]… [--delete] <file or folder>…`
//!
//! - `--to`: the presets folder to write into (default: next to the `.rpl` files).
//! - `--effects`: where to look for the plugin a library belongs to, for its name in REAPER
//!   (`loser/3BandEQ`); default REAPER's Effects folders. Not found: its file name.
//! - A preset already in the target file stays; `--delete` removes the `.rpl` once written.
//! - `10-band EQ.rpl` (the built-in EQ's): its JSFX, `MasterChain/10-band EQ`.
//! - Without files: the `jsfx_presets` folders of earlier versions, into REAPER's presets folder
//!   (without REAPER: MasterChain's own `presets`).

use masterchain_core::reaper::EQ_JSFX_PATH;
use masterchain_core::{reaper_presets, rpl};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

/// The plugin's path under an Effects folder whose file name (without extension) is `stem`.
fn find_plugin(stem: &str, effects: &[PathBuf]) -> Option<String> {
    fn walk(dir: &Path, root: &Path, stem: &str, depth: usize) -> Option<String> {
        if depth > 6 {
            return None;
        }
        let mut entries: Vec<PathBuf> = std::fs::read_dir(dir).ok()?.flatten().map(|e| e.path()).collect();
        entries.sort();
        for path in &entries {
            let name = path.file_name()?.to_string_lossy();
            if path.is_file() && (name == stem || name.strip_suffix(".jsfx") == Some(stem)) {
                return Some(path.strip_prefix(root).ok()?.to_string_lossy().replace('\\', "/"));
            }
        }
        entries.iter().filter(|p| p.is_dir()).find_map(|p| walk(p, root, stem, depth + 1))
    }
    effects.iter().find_map(|root| walk(root, root, stem, 0))
}

/// The plugin a library of your presets belongs to (as REAPER names it).
fn plugin_of(library: &Path, effects: &[PathBuf]) -> String {
    let stem = library.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    if stem == "10-band EQ" {
        return EQ_JSFX_PATH.into();
    }
    find_plugin(&stem, effects).unwrap_or(stem)
}

fn convert(library: &Path, to: Option<&Path>, effects: &[PathBuf], delete: bool) -> Result<String, String> {
    let text = std::fs::read(library).map_err(|e| e.to_string())?;
    let (_, presets) = rpl::parse_js(&String::from_utf8_lossy(&text)).ok_or("no preset library")?;
    let plugin = plugin_of(library, effects);
    let folder = to.map(Path::to_path_buf).unwrap_or_else(|| library.parent().unwrap_or(Path::new(".")).to_path_buf());
    let target = folder.join(reaper_presets::js_file_name(&plugin));
    let mut existing = reaper_presets::load(&target);
    let mut added = 0;
    for preset in presets {
        if !existing.iter().any(|p| p.name == preset.name) {
            existing.push(preset);
            added += 1;
        }
    }
    reaper_presets::save(&target, &existing).map_err(|e| e.to_string())?;
    if delete {
        std::fs::remove_file(library).map_err(|e| e.to_string())?;
    }
    Ok(format!("{}: {added} preset(s) → {} ({plugin})", library.display(), target.display()))
}

fn libraries(args: &[PathBuf]) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for arg in args {
        if arg.is_dir() {
            let mut found: Vec<PathBuf> = std::fs::read_dir(arg)
                .into_iter()
                .flatten()
                .flatten()
                .map(|e| e.path())
                .filter(|p| p.extension().is_some_and(|e| e == "rpl"))
                .collect();
            found.sort();
            out.extend(found);
        } else {
            out.push(arg.clone());
        }
    }
    out
}

fn default_effects() -> Vec<PathBuf> {
    let home = std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default();
    [home.join("Library/Application Support/REAPER/Effects"), home.join(".config/REAPER/Effects")].into_iter().filter(|p| p.is_dir()).collect()
}

pub fn run(args: Vec<String>) -> ExitCode {
    let usage = "usage: masterchain-convert presets [--to <folder>] [--effects <folder>]… [--delete] <file or folder>…";
    let mut args = args.into_iter();
    let (mut to, mut effects, mut delete, mut paths) = (None, Vec::new(), false, Vec::new());
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--to" => to = args.next().map(PathBuf::from),
            "--effects" => effects.extend(args.next().map(PathBuf::from)),
            "--delete" => delete = true,
            "-h" | "--help" => {
                println!("{usage}");
                return ExitCode::SUCCESS;
            }
            _ => paths.push(PathBuf::from(arg)),
        }
    }
    if paths.is_empty() {
        // The presets folders of earlier versions, into REAPER's presets folder (without REAPER:
        // MasterChain's own `presets` beside them).
        let reaper = crate::home().join("Library/Application Support/REAPER");
        let reaper = [reaper, crate::config_home().join("REAPER")].into_iter().find(|p| p.is_dir());
        for base in crate::data_folders() {
            let folder = base.join("jsfx_presets");
            if folder.is_dir() {
                if to.is_none() {
                    to = Some(reaper.as_ref().map_or_else(|| base.join("presets"), |r| r.join("presets")));
                }
                paths.push(folder);
            }
        }
        if paths.is_empty() {
            eprintln!("No presets of an earlier version found; give the files or folders to convert.");
            eprintln!("{usage}");
            return ExitCode::FAILURE;
        }
    }
    if effects.is_empty() {
        effects = default_effects();
    }
    let mut failed = false;
    for library in libraries(&paths) {
        match convert(&library, to.as_deref(), &effects, delete) {
            Ok(message) => println!("{message}"),
            Err(error) => {
                eprintln!("{}: {error}", library.display());
                failed = true;
            }
        }
    }
    if failed {
        ExitCode::FAILURE
    } else {
        ExitCode::SUCCESS
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use masterchain_core::reaper_presets::JsPreset;

    #[test]
    fn libraries_become_reaper_preset_files() {
        let dir = std::env::temp_dir().join(format!("rpl2ini-{}", uuid::Uuid::new_v4()));
        let effects = dir.join("Effects");
        std::fs::create_dir_all(effects.join("loser")).unwrap();
        std::fs::write(effects.join("loser/3BandEQ"), "desc:x").unwrap();
        let old = dir.join("old");
        std::fs::create_dir_all(&old).unwrap();
        let bank = rpl::Bank { name: "JS: 3-Band EQ".into(), presets: vec![rpl::Preset { name: "Warm".into(), sliders: [(0, 3.0)].into() }] };
        std::fs::write(old.join("3BandEQ.rpl"), rpl::serialize(&bank)).unwrap();
        std::fs::write(old.join("10-band EQ.rpl"), rpl::serialize(&bank)).unwrap();
        let out = dir.join("presets");
        // one already there stays
        reaper_presets::save(&out.join("js-loser_3BandEQ.ini"), &[JsPreset { name: "Warm".into(), sliders: [(0, 9.0)].into(), data: vec![] }]).unwrap();
        for library in libraries(std::slice::from_ref(&old)) {
            convert(&library, Some(&out), std::slice::from_ref(&effects), true).unwrap();
        }
        assert_eq!(reaper_presets::load(&out.join("js-loser_3BandEQ.ini"))[0].sliders[&0], 9.0);
        assert_eq!(reaper_presets::load(&out.join("js-MasterChain_10-band EQ.ini"))[0].name, "Warm");
        assert!(libraries(std::slice::from_ref(&old)).is_empty());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
