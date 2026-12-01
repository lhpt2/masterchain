//! Turns chain files of earlier MasterChain versions (`.msfxchain`, JSON) into REAPER FX chains
//! (`.RfxChain`) – the chain files MasterChain reads and writes now. With the same code the apps
//! use (`masterchain_core::reaper`), so nothing of a chain is lost.
//!
//! Usage: `masterchain-convert chains [--to <folder>] [--delete] [--force] <file or folder>…`
//! Folders: every `.msfxchain` in them. The new file goes into `--to` (default: next to the old
//! one); an existing `.RfxChain` of the same name stays unless `--force`; `--delete` removes the
//! old file once the new one is written. Without files: the chain folders of earlier versions
//! (`fx_chains`, `FX Chains` in MasterChain's folder), into its `FXChains`.

use masterchain_core::chain::{ChainPreset, Slot};
use masterchain_core::json;
use masterchain_core::reaper;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

const OLD_EXTENSION: &str = "msfxchain";

/// An `.msfxchain` file's text as an `.RfxChain`'s; with the number of effects this version
/// doesn't know (left out).
fn convert(text: &str) -> Result<(String, usize), String> {
    let chain: ChainPreset = json::from_str(text).map_err(|e| e.to_string())?;
    let skipped = cson_edit::parse(text).map_or(0, |doc| json::undecodable::<Slot>(doc.root(), "slots"));
    Ok((reaper::chain_to_rfx(&chain), skipped))
}

fn files(args: &[PathBuf]) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for arg in args {
        if arg.is_dir() {
            let mut found: Vec<PathBuf> = std::fs::read_dir(arg)
                .into_iter()
                .flatten()
                .flatten()
                .map(|e| e.path())
                .filter(|p| p.extension().is_some_and(|e| e == OLD_EXTENSION))
                .collect();
            found.sort();
            out.extend(found);
        } else {
            out.push(arg.clone());
        }
    }
    out
}

fn convert_file(path: &Path, to: Option<&Path>, force: bool, delete: bool) -> Result<String, String> {
    let target = match to {
        Some(folder) => {
            std::fs::create_dir_all(folder).map_err(|e| e.to_string())?;
            folder.join(path.file_name().unwrap_or_default()).with_extension(reaper::CHAIN_EXTENSION)
        }
        None => path.with_extension(reaper::CHAIN_EXTENSION),
    };
    if target.exists() && !force {
        return Ok(format!("kept {} (exists; --force replaces it)", target.display()));
    }
    let text = std::fs::read_to_string(path).map_err(|e| e.to_string())?;
    let (rfx, skipped) = convert(&text)?;
    std::fs::write(&target, rfx).map_err(|e| e.to_string())?;
    if delete {
        std::fs::remove_file(path).map_err(|e| e.to_string())?;
    }
    let note = if skipped > 0 { format!(" ({skipped} effect(s) of unknown kinds left out)") } else { String::new() };
    Ok(format!("wrote {}{note}", target.display()))
}

pub fn run(args: Vec<String>) -> ExitCode {
    let mut force = false;
    let mut delete = false;
    let mut to: Option<PathBuf> = None;
    let mut paths = Vec::new();
    let mut args = args.into_iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--to" => to = args.next().map(PathBuf::from),
            "--force" => force = true,
            "--delete" => delete = true,
            "-h" | "--help" => {
                println!("usage: masterchain-convert chains [--to <folder>] [--delete] [--force] <file or folder>…");
                return ExitCode::SUCCESS;
            }
            _ => paths.push(PathBuf::from(arg)),
        }
    }
    if paths.is_empty() {
        // The chain folders of earlier versions, into FXChains beside them.
        for base in crate::data_folders() {
            for former in ["fx_chains", "fx chains", "FX Chains"] {
                let folder = base.join(former);
                if folder.is_dir() {
                    if to.is_none() {
                        to = Some(base.join("FXChains"));
                    }
                    paths.push(folder);
                }
            }
        }
        if paths.is_empty() {
            eprintln!("No chains of an earlier version found; give the files or folders to convert.");
            eprintln!("usage: masterchain-convert chains [--to <folder>] [--delete] [--force] <file or folder>…");
            return ExitCode::FAILURE;
        }
    }
    let mut failed = false;
    for file in files(&paths) {
        match convert_file(&file, to.as_deref(), force, delete) {
            Ok(message) => println!("{message}"),
            Err(error) => {
                eprintln!("{}: {error}", file.display());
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

    #[test]
    fn an_earlier_chain_comes_through_whole() {
        let json = r#"{"name":"Vocal","version":1,"rack":{"x":10},"slots":[
            {"effect":{"eq":{"_0":{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A10","name":"Warm","gains":[1,2,3,4,5,6,7,8,9,10],"qs":[1.41,1.41,1.41,1.41,1.41,1.41,1.41,1.41,1.41,0.7],"preamp":-3}}},"bypassed":false,"inputGain":-2,"outputGain":1.5,"wet":0.5},
            {"effect":{"jsfx":{"path":"/fx/comp","sliders":{"0":-12}}},"bypassed":true,"inputGain":0,"outputGain":0,"window":{"x":1}},
            {"effect":{"vst9":{"id":"x"}},"bypassed":false,"inputGain":0,"outputGain":0}
        ]}"#;
        let (rfx, skipped) = convert(json).unwrap();
        assert_eq!(skipped, 1);
        let original: ChainPreset = json::from_str(json).unwrap();
        let (back, _) = reaper::rfx_to_chain(&rfx, "Vocal");
        assert_eq!(back.rack, original.rack);
        assert_eq!(back.slots.len(), 2);
        assert_eq!(back.slots[1], original.slots[1]);
        let (masterchain_core::chain::Effect::Eq { profile: a }, masterchain_core::chain::Effect::Eq { profile: b }) = (&back.slots[0].effect, &original.slots[0].effect) else { panic!() };
        assert_eq!((&a.name, &a.gains, &a.qs, a.preamp), (&b.name, &b.gains, &b.qs, b.preamp));
        assert_eq!((back.slots[0].input_gain, back.slots[0].output_gain, back.slots[0].wet), (-2.0, 1.5, Some(0.5)));
        assert!(convert("{\"slots\": [").is_err());
    }

    #[test]
    fn converts_a_folder() {
        let dir = std::env::temp_dir().join(format!("msfx-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("A.msfxchain"), r#"{"name":"A","slots":[]}"#).unwrap();
        std::fs::write(dir.join("other.txt"), "x").unwrap();
        assert_eq!(files(std::slice::from_ref(&dir)), vec![dir.join("A.msfxchain")]);
        convert_file(&dir.join("A.msfxchain"), Some(&dir.join("FXChains")), false, true).unwrap();
        assert!(dir.join("FXChains/A.RfxChain").exists());
        assert!(!dir.join("A.msfxchain").exists());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
