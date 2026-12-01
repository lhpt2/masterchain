//! `masterchain-convert`: converts MasterChain's files of earlier versions to the current ones –
//! one program on its own (neither MasterChain nor its source is needed to run it).
//!
//! ```text
//! masterchain-convert mac-settings [<folder>]      macOS: settings.cson (versions 1, 2) → settings,
//!                                                  current scene, UI state; scenes' chains readable
//! masterchain-convert linux-settings [--delete] [<folder>]
//!                                                  Linux: settings.cson + current.cson → one file
//! masterchain-convert chains [options] [<file or folder>…]
//!                                                  .msfxchain → REAPER FX chains (.RfxChain)
//! masterchain-convert presets [options] [<file or folder>…]
//!                                                  .rpl libraries → REAPER preset files (.ini)
//! ```
//!
//! Each command without files looks in MasterChain's folders itself. Quit MasterChain first.

use std::path::PathBuf;
use std::process::ExitCode;

mod chains;
mod linux_settings;
mod mac_settings;
mod presets;

const USAGE: &str = "usage: masterchain-convert <command> [options]

commands:
  mac-settings [<folder>]                    macOS settings of earlier versions → version 3
  linux-settings [--delete] [<folder>]       Linux: settings.cson and current.cson → one file
  chains [--to <folder>] [--delete] [--force] [<file or folder>…]
                                             .msfxchain chain files → .RfxChain
  presets [--to <folder>] [--effects <folder>]… [--delete] [<file or folder>…]
                                             .rpl preset libraries → REAPER .ini presets

Without files, each command looks in MasterChain's folders. Quit MasterChain first.";

fn main() -> ExitCode {
    let mut args = std::env::args().skip(1);
    let Some(command) = args.next() else {
        eprintln!("{USAGE}");
        return ExitCode::FAILURE;
    };
    let rest: Vec<String> = args.collect();
    match command.as_str() {
        "mac-settings" => mac_settings::run(rest),
        "linux-settings" => linux_settings::run(rest),
        "chains" => chains::run(rest),
        "presets" => presets::run(rest),
        "-h" | "--help" | "help" => {
            println!("{USAGE}");
            ExitCode::SUCCESS
        }
        "-V" | "--version" => {
            println!("masterchain-convert {}", env!("CARGO_PKG_VERSION"));
            ExitCode::SUCCESS
        }
        other => {
            eprintln!("unknown command “{other}”\n\n{USAGE}");
            ExitCode::FAILURE
        }
    }
}

pub(crate) fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default()
}

pub(crate) fn config_home() -> PathBuf {
    std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from).unwrap_or_else(|| home().join(".config"))
}

/// MasterChain's data folders that are there (macOS, Linux).
pub(crate) fn data_folders() -> Vec<PathBuf> {
    let linux = std::env::var_os("XDG_DATA_HOME").map(PathBuf::from).unwrap_or_else(|| home().join(".local/share"));
    [home().join("Library/Application Support/MasterChain"), linux.join("masterchain")]
        .into_iter()
        .filter(|p| p.is_dir())
        .collect()
}
