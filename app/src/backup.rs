//! A whole MasterChain in one file, as on the Mac: `.tar.xz` with
//! - `MasterChain/` – the data folder (~/.local/share/masterchain: scenes, chains, presets, JSFX
//!   of its own) and `settings.linux.cson` (~/.config/masterchain/settings.cson);
//! - `Plugins/JSFX/` – the JSFX used, with what they import, by their path in their folder;
//! - `Plugins/CLAP/` – the CLAP effects used, as installed here (Linux builds);
//! - `backup.cson` – what it holds: the target system, where each plugin was, what is missing.
//!
//! Restoring puts the data folder in place (the one there is kept beside it), the settings into
//! ~/.config/masterchain, the JSFX into the JSFX folder and the CLAP effects into ~/.clap, and
//! changes the JSFX paths in the files to where they are now. A Mac's backup gives the scenes,
//! chains, presets and JSFX (its Audio Units and CLAP builds don't run here).

use crate::model::Folders;
use masterchain_core::json::{self, Opaque};
use masterchain_core::reaper;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

pub const MANIFEST: &str = "backup.cson";
const FOLDER: &str = "MasterChain";
const LINUX_SETTINGS: &str = "settings.linux.cson";

/// What a backup holds, as `backup.cson` lists it (the same fields as the Mac's).
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Manifest {
    pub version: u32,
    pub target: String,
    pub created: String,
    pub app: String,
    /// JSFX: the path it had → its path in the archive (under Plugins/JSFX).
    pub jsfx: BTreeMap<String, String>,
    #[serde(rename = "audioUnits")]
    pub audio_units: BTreeMap<String, String>,
    /// CLAP effects: plugin ID → its file or folder in the archive (under Plugins/CLAP).
    pub clap: BTreeMap<String, String>,
    /// Plugins used but not in the archive, with why.
    pub missing: Vec<String>,
}

/// The plugins a value uses: JSFX paths, CLAP IDs with their names.
fn walk(value: &Opaque, jsfx: &mut BTreeSet<String>, clap: &mut BTreeMap<String, String>) {
    match value {
        Opaque::Array(items) => items.iter().for_each(|v| walk(v, jsfx, clap)),
        Opaque::Object(fields) => {
            let field = |o: &Opaque, key: &str| match o {
                Opaque::Object(f) => f.iter().find(|(k, _)| k == key).map(|(_, v)| v.clone()),
                _ => None,
            };
            for (key, v) in fields {
                match (key.as_str(), v) {
                    ("jsfx", o) => {
                        if let Some(Opaque::Str(path)) = field(o, "path") {
                            jsfx.insert(path);
                        }
                    }
                    ("clap", o) => {
                        if let Some(Opaque::Str(id)) = field(o, "id") {
                            let name = match field(o, "name") {
                                Some(Opaque::Str(n)) => n,
                                _ => id.clone(),
                            };
                            clap.insert(id, name);
                        }
                    }
                    _ => {}
                }
                walk(v, jsfx, clap);
            }
        }
        _ => {}
    }
}

/// The plugins the files in a folder (CSON, scenes, REAPER chains) and the settings use.
pub fn used_plugins(folders: &[&Path], files: &[&Path]) -> (BTreeSet<String>, BTreeMap<String, String>) {
    let mut jsfx = BTreeSet::new();
    let mut clap = BTreeMap::new();
    let mut paths: Vec<PathBuf> = files.iter().map(|p| p.to_path_buf()).collect();
    for folder in folders {
        collect_files(folder, &mut paths);
    }
    for path in paths {
        let Ok(text) = fs::read_to_string(&path) else { continue };
        let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
        let value: Option<Opaque> = if ext == reaper::CHAIN_EXTENSION {
            let name = path.file_stem().and_then(|s| s.to_str()).unwrap_or("");
            json::to_string(&reaper::rfx_to_chain(&text, name).0).ok().and_then(|t| json::from_str(&t).ok())
        } else if ["cson", "json", "mcscene"].contains(&ext) {
            json::from_str(&text).ok()
        } else {
            None
        };
        if let Some(value) = value {
            walk(&value, &mut jsfx, &mut clap);
        }
    }
    (jsfx, clap)
}

fn collect_files(folder: &Path, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(folder) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            collect_files(&path, out);
        } else {
            out.push(path);
        }
    }
}

/// A JSFX's path resolved in the JSFX folders (absolute, or relative to one of them).
fn resolve_jsfx(path: &str, folders: &[PathBuf]) -> Option<PathBuf> {
    let p = Path::new(path);
    if p.is_absolute() {
        return p.exists().then(|| p.to_path_buf());
    }
    folders.iter().map(|f| f.join(path)).find(|f| f.exists())
}

/// Its path relative to the JSFX folder it is in (else its file name).
fn relative_path(path: &Path, folders: &[PathBuf]) -> PathBuf {
    folders
        .iter()
        .find_map(|f| path.strip_prefix(f).ok().map(Path::to_path_buf))
        .unwrap_or_else(|| PathBuf::from(path.file_name().unwrap_or_default()))
}

/// A JSFX and the files it imports (beside it or in a JSFX folder), each with its archive path.
fn with_imports(path: &Path, folders: &[PathBuf]) -> Vec<(PathBuf, PathBuf)> {
    let mut result = Vec::new();
    let mut seen = BTreeSet::new();
    let mut queue = vec![path.to_path_buf()];
    while let Some(file) = queue.pop() {
        if !seen.insert(file.clone()) {
            continue;
        }
        result.push((file.clone(), relative_path(&file, folders)));
        let Ok(text) = fs::read_to_string(&file) else { continue };
        for line in text.lines() {
            let Some(name) = line.trim().strip_prefix("import ") else { continue };
            let name = name.trim();
            let beside = file.parent().map(|d| d.join(name));
            if let Some(found) = beside.into_iter().chain(folders.iter().map(|f| f.join(name))).find(|c| c.exists()) {
                queue.push(found);
            }
        }
    }
    result
}

fn copy_all(from: &Path, to: &Path) -> std::io::Result<()> {
    if from.is_dir() {
        fs::create_dir_all(to)?;
        for entry in fs::read_dir(from)?.flatten() {
            copy_all(&entry.path(), &to.join(entry.file_name()))?;
        }
        Ok(())
    } else {
        if let Some(parent) = to.parent() {
            fs::create_dir_all(parent)?;
        }
        fs::copy(from, to).map(|_| ())
    }
}

fn run(program: &str, args: &[&std::ffi::OsStr]) -> Result<(), String> {
    let status = Command::new(program).args(args).status().map_err(|e| format!("{program}: {e}"))?;
    status.success().then_some(()).ok_or_else(|| format!("{program} failed ({status})"))
}

fn staging(kind: &str) -> PathBuf {
    std::env::temp_dir().join(format!("masterchain-{kind}-{}", std::process::id()))
}

/// The installed CLAP effects: ID → their file or folder.
fn installed_clap() -> BTreeMap<String, PathBuf> {
    masterchain_clap::Clap::new().effects().into_iter().map(|d| (d.id, d.path)).collect()
}

/// Packs everything into `destination` (`.tar.xz`); returns what it holds.
pub fn create(destination: &Path, folders: &Folders) -> Result<Manifest, String> {
    let data = folders.scenes.parent().ok_or("no data folder")?.to_path_buf();
    let stage = staging("backup");
    let _ = fs::remove_dir_all(&stage);
    let result = (|| {
        let base = stage.join(FOLDER);
        copy_all(&data, &base).map_err(|e| e.to_string())?;
        if folders.settings.exists() {
            fs::copy(&folders.settings, base.join(LINUX_SETTINGS)).map_err(|e| e.to_string())?;
        }
        let mut manifest = Manifest {
            version: 1,
            target: "linux".into(),
            created: chrono_now(),
            app: format!("MasterChain for Linux {}", env!("CARGO_PKG_VERSION")),
            ..Default::default()
        };
        let (jsfx, clap) = used_plugins(&[&data], &[&folders.settings]);
        for path in jsfx {
            let Some(resolved) = resolve_jsfx(&path, &folders.jsfx) else {
                manifest.missing.push(format!("JSFX {path}: not found"));
                continue;
            };
            for (file, in_archive) in with_imports(&resolved, &folders.jsfx) {
                copy_all(&file, &stage.join("Plugins/JSFX").join(&in_archive)).map_err(|e| e.to_string())?;
            }
            manifest.jsfx.insert(path, relative_path(&resolved, &folders.jsfx).to_string_lossy().into());
        }
        if !clap.is_empty() {
            let installed = installed_clap();
            for (id, name) in clap {
                let Some(path) = installed.get(&id) else {
                    manifest.missing.push(format!("CLAP {name}: not installed"));
                    continue;
                };
                let file = path.file_name().unwrap_or_default();
                copy_all(path, &stage.join("Plugins/CLAP").join(file)).map_err(|e| e.to_string())?;
                manifest.clap.insert(id, file.to_string_lossy().into());
            }
        }
        fs::write(stage.join(MANIFEST), json::to_cson(&manifest).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
        run("tar", &["-cJf".as_ref(), destination.as_os_str(), "-C".as_ref(), stage.as_os_str(), FOLDER.as_ref(), "Plugins".as_ref(), MANIFEST.as_ref()]
            .into_iter()
            .filter(|a| *a != std::ffi::OsStr::new("Plugins") || stage.join("Plugins").exists())
            .collect::<Vec<_>>())?;
        Ok(manifest)
    })();
    let _ = fs::remove_dir_all(&stage);
    result
}

/// Unpacks a backup and puts it in place. Returns the manifest and notes for the person.
pub fn restore(archive: &Path, folders: &Folders) -> Result<(Manifest, Vec<String>), String> {
    let data = folders.scenes.parent().ok_or("no data folder")?.to_path_buf();
    let stage = staging("restore");
    let _ = fs::remove_dir_all(&stage);
    fs::create_dir_all(&stage).map_err(|e| e.to_string())?;
    let result = (|| {
        run("tar", &["-xJf".as_ref(), archive.as_os_str(), "-C".as_ref(), stage.as_os_str()])?;
        let text = fs::read_to_string(stage.join(MANIFEST)).map_err(|e| e.to_string())?;
        let manifest: Manifest = json::from_str(&text).map_err(|e| e.to_string())?;
        let mut notes = manifest.missing.clone();
        let jsfx_folder = folders.jsfx.first().cloned().ok_or("no JSFX folder")?;

        // CLAP effects: only Linux builds (installed ones stay)
        let claps = stage.join("Plugins/CLAP");
        if manifest.target == "linux" {
            let home = dirs::home_dir().ok_or("no home folder")?.join(".clap");
            for entry in fs::read_dir(&claps).into_iter().flatten().flatten() {
                let target = home.join(entry.file_name());
                if !target.exists() {
                    copy_all(&entry.path(), &target).map_err(|e| e.to_string())?;
                }
            }
        } else if claps.exists() || !manifest.audio_units.is_empty() {
            notes.push("Its Audio Units and CLAP effects are a Mac's: install their Linux builds here.".into());
        }

        // JSFX into the JSFX folder (ones there stay); their paths changed to where they are now
        let jsfx_source = stage.join("Plugins/JSFX");
        let mut files = Vec::new();
        collect_files(&jsfx_source, &mut files);
        for file in files {
            let Ok(relative) = file.strip_prefix(&jsfx_source) else { continue };
            let target = jsfx_folder.join(relative);
            if !target.exists() {
                copy_all(&file, &target).map_err(|e| e.to_string())?;
            }
        }
        let replacements: Vec<(String, String)> = manifest
            .jsfx
            .iter()
            .filter(|(old, _)| old.starts_with('/'))
            .map(|(old, relative)| (old.clone(), jsfx_folder.join(relative).to_string_lossy().into()))
            .collect();

        // the data folder: the one there kept beside it; a Mac's own files left out
        let restored = stage.join(FOLDER);
        let mut files = Vec::new();
        collect_files(&restored, &mut files);
        for file in files {
            if file.extension().is_some_and(|e| e == "cson" || e == "mcscene") {
                if let Ok(mut text) = fs::read_to_string(&file) {
                    for (old, new) in &replacements {
                        text = text.replace(&format!("\"{old}\""), &format!("\"{new}\""));
                    }
                    let _ = fs::write(&file, text);
                }
            }
        }
        if manifest.target != "linux" {
            for own in ["settings.cson", "current.mcscene", "plugin-states", "backup-settings"] {
                let path = restored.join(own);
                let _ = if path.is_dir() { fs::remove_dir_all(&path) } else { fs::remove_file(&path) };
            }
        }
        let settings = restored.join(LINUX_SETTINGS);
        if settings.exists() {
            if folders.settings.exists() {
                let _ = fs::copy(&folders.settings, folders.settings.with_extension("cson.before-restore"));
                notes.push("Your settings as they were: settings.cson.before-restore.".into());
            }
            if let Some(parent) = folders.settings.parent() {
                fs::create_dir_all(parent).map_err(|e| e.to_string())?;
            }
            fs::rename(&settings, &folders.settings).or_else(|_| fs::copy(&settings, &folders.settings).map(|_| ())).map_err(|e| e.to_string())?;
        }
        if data.exists() {
            let kept = data.with_file_name(format!("masterchain before restore {}", chrono_now().replace(':', "-")));
            fs::rename(&data, &kept).map_err(|e| e.to_string())?;
            notes.push(format!("Your data folder as it was is kept as “{}”.", kept.display()));
            // the JSFX just put there are in the old folder now: into the new one too
            if jsfx_folder.starts_with(&data) {
                let moved = kept.join(jsfx_folder.strip_prefix(&data).unwrap_or(Path::new("")));
                let _ = copy_all(&moved, &restored.join(jsfx_folder.strip_prefix(&data).unwrap_or(Path::new(""))));
            }
        }
        fs::rename(&restored, &data).or_else(|_| copy_all(&restored, &data)).map_err(|e| e.to_string())?;
        Ok((manifest, notes))
    })();
    let _ = fs::remove_dir_all(&stage);
    result
}

/// Now, as `YYYY-MM-DDTHH:MM:SSZ` (UTC).
fn chrono_now() -> String {
    let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let (days, rest) = (secs / 86400, secs % 86400);
    // civil from days (Howard Hinnant)
    let z = days as i64 + 719468;
    let era = z.div_euclid(146097);
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}Z", rest / 3600, rest % 3600 / 60, rest % 60)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_the_plugins_files_use() {
        let dir = std::env::temp_dir().join(format!("mc-backup-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("scenes")).unwrap();
        fs::write(dir.join("scenes/a.mcscene"), "chains: [{slots: [{kind: {jsfx: {path: \"/fx/comp\"}}}, {kind: {clap: {id: \"org.x\", name: \"X\"}}}]}]\n").unwrap();
        let (jsfx, clap) = used_plugins(&[&dir], &[]);
        assert_eq!(jsfx.into_iter().collect::<Vec<_>>(), vec!["/fx/comp".to_string()]);
        assert_eq!(clap.get("org.x").map(String::as_str), Some("X"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn jsfx_come_with_their_imports() {
        let dir = std::env::temp_dir().join(format!("mc-backup-imports-{}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join("sub")).unwrap();
        fs::write(dir.join("sub/fx"), "desc: x\nimport lib.jsfx-inc\n").unwrap();
        fs::write(dir.join("lib.jsfx-inc"), "// lib\n").unwrap();
        let files = with_imports(&dir.join("sub/fx"), std::slice::from_ref(&dir));
        let archived: BTreeSet<PathBuf> = files.into_iter().map(|(_, a)| a).collect();
        assert_eq!(archived, [PathBuf::from("sub/fx"), PathBuf::from("lib.jsfx-inc")].into());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn dates_are_utc() {
        assert_eq!(chrono_now().len(), 20);
    }
}
