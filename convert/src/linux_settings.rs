//! Linux: earlier versions kept the settings (`settings.cson`) and the current setup
//! (`current.cson`) apart; now the whole state is one file, a scene – `settings.cson` with the
//! settings under `allSettings`, as on the Mac. This turns the two files into that one.
//!
//! Usage: `masterchain-convert linux-settings [--delete] [<config folder>]` (default: ~/.config/masterchain).
//! `--delete` removes `current.cson` once merged; a `settings.cson` that already is a scene stays.

use masterchain_core::json::{self, Opaque};
use std::path::PathBuf;
use std::process::ExitCode;

/// The one file's text from the two files' texts; None if `settings` already is the one file.
fn merge(current: &str, settings: Option<&str>) -> Result<Option<String>, String> {
    let settings: Option<Opaque> = settings.map(|t| json::from_str(t).map_err(|e| format!("settings.cson: {e}"))).transpose()?;
    if settings.as_ref().is_some_and(|s| s.get("routes").is_some()) {
        return Ok(None);
    }
    let Opaque::Object(mut scene) = json::from_str::<Opaque>(current).map_err(|e| format!("current.cson: {e}"))? else {
        return Err("current.cson: not a scene".into());
    };
    scene.retain(|(k, _)| k != "allSettings");
    if let Some(settings) = settings {
        scene.push(("allSettings".into(), settings));
    }
    json::to_cson(&Opaque::Object(scene)).map(Some).map_err(|e| e.to_string())
}

pub fn run(args: Vec<String>) -> ExitCode {
    let mut delete = false;
    let mut folder = None;
    for arg in args {
        match arg.as_str() {
            "--delete" => delete = true,
            "-h" | "--help" => {
                println!("usage: masterchain-convert linux-settings [--delete] [<config folder>]");
                return ExitCode::SUCCESS;
            }
            _ => folder = Some(PathBuf::from(arg)),
        }
    }
    let folder = folder.unwrap_or_else(|| {
        std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config")).join("masterchain")
    });
    let (current, settings) = (folder.join("current.cson"), folder.join("settings.cson"));
    let Ok(current_text) = std::fs::read_to_string(&current) else {
        println!("{}: nothing to merge (no current.cson)", folder.display());
        return ExitCode::SUCCESS;
    };
    match merge(&current_text, std::fs::read_to_string(&settings).ok().as_deref()) {
        Ok(Some(text)) => {
            if let Err(e) = std::fs::write(&settings, text) {
                eprintln!("{}: {e}", settings.display());
                return ExitCode::FAILURE;
            }
            if delete {
                let _ = std::fs::remove_file(&current);
            }
            println!("wrote {} (the settings and the current setup)", settings.display());
            ExitCode::SUCCESS
        }
        Ok(None) => {
            println!("{} already holds the whole state", settings.display());
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn two_files_become_one_scene() {
        let current = "name: \"Live\"\nroutes: [1, 2]\nvolumes: []\nchains: []\n";
        let settings = "makeDefault: false\nrules: []\n";
        let text = merge(current, Some(settings)).unwrap().unwrap();
        let scene: masterchain_core::scene::Scene = json::from_str(&text).unwrap();
        assert_eq!(scene.name, "Live");
        assert_eq!(scene.all_settings.unwrap().get("makeDefault"), Some(&Opaque::Bool(false)));
        // already one file: left as it is
        assert!(merge(current, Some(&text)).unwrap().is_none());
    }
}
