//! macOS: converts MasterChain's settings of earlier versions to version 3, which the app reads
//! (it leaves files of an earlier format alone):
//!
//! - version 1: `settings.cson` was a flat list of the app's internal keys;
//! - version 2: grouped by subject with readable names, but all in `settings.cson`;
//! - version 3: `settings.cson` (how MasterChain behaves) and `ui-state.cson` (tabs, markers);
//!   what plays (routing, outputs, chains, mixes, windows) is `current.mcscene`, a scene the app
//!   writes from the state it keeps itself – at its next launch, so it isn't made here; chains
//!   readable: JSFX sliders as a list, plugins' opaque states as files in `plugin-states`.
//!
//! Scenes (`scenes/*.mcscene`) get readable chains too and their settings (`allSettings`) the
//! version 3 layout. Copies of the old files are kept in `backup-settings`.
//!
//! Usage: `masterchain-convert mac-settings [<folder>]` (default: ~/Library/Application Support/MasterChain).
//! Quit MasterChain first. Files already converted stay as they are.
//!
//! The table below is where each internal key goes – the same as the app's `settingFields`
//! (next to its state classes) at the time of the change; a one-off, so it isn't kept in step.
//! JSFX slider names aren't known here: the app adds them the next time it writes the files.

use masterchain_core::json::{self, Opaque};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

const VERSION: i64 = 3;
/// Volumes at or below this are silence.
const SILENCE_DB: f64 = -150.0;
const STATES: &str = "plugin-states";

enum Place {
    Path(&'static str),
    Interface(&'static str),
}
use Place::{Interface, Path as At};

#[derive(Clone, Copy, PartialEq)]
enum Form {
    Plain,
    Json,
    OutputVolumes,
    Language,
    Chains,
}
use Form::*;

#[derive(Clone, Copy, PartialEq, Debug)]
enum File {
    Settings,
    Current,
    Ui,
}
use File::*;

impl File {
    const ALL: [File; 3] = [Settings, Current, Ui];
    fn name(self) -> &'static str {
        match self {
            Settings => "settings.cson",
            Current => "current.cson",
            Ui => "ui-state.cson",
        }
    }
}

#[rustfmt::skip]
const FIELDS: &[(&str, Place, Form, File)] = &[
    ("AppleLanguages", At("general.language"), Language, Settings),
    ("volumeKeysEnabled", At("general.volume_keys"), Plain, Settings),
    ("volumeKeysChangeIdleOutputs", At("general.volume_keys_change_idle_outputs"), Plain, Settings),
    ("dockQuitBehavior", At("general.dock_quit"), Plain, Settings),
    ("outputDeviceUID", At("audio.interface"), Plain, Settings),
    ("captureDevice", At("audio.capture"), Plain, Current),
    ("realtimeMode", At("audio.realtime_mode"), Plain, Settings),
    ("realtimeBufferFrames", At("audio.buffer_frames"), Plain, Settings),
    ("safetyMute", At("audio.safety_mute"), Plain, Settings),
    ("safetyLimitDB", At("audio.safety_limit_db"), Plain, Settings),
    ("sampleRateRestarts", At("audio.sample_rate_restarts"), Plain, Settings),
    ("interfaceCombination", At("audio.combined_interfaces"), Json, Settings),
    ("channelNames", At("audio.channel_names"), Plain, Settings),
    ("channelNamesToDevice", At("audio.write_channel_names"), Plain, Settings),
    ("routingShowsAllOutputs", At("routing.show_all_outputs"), Plain, Settings),
    ("routingMatrixSinglePoints", At("routing.single_points"), Plain, Settings),
    ("colorCodePairs", At("colors.color_coding"), Plain, Current),
    ("distinctColors", At("colors.distinct"), Plain, Settings),
    ("pairColors", At("colors.chosen"), Plain, Current),
    ("routesByDevice", Interface("routing"), Plain, Current),
    ("pairVolumesByDevice", Interface("outputs"), OutputVolumes, Current),
    ("currentStatesByDevice", Interface("current_scene"), Plain, Ui),
    ("startupStatesByDevice", Interface("launch_scene"), Plain, Settings),
    ("sceneFingerprintsByDevice", Interface("scene_fingerprint"), Plain, Ui),
    ("wasRunning", At("app.was_running"), Plain, Ui),
    ("currentSceneDigest", At("app.current_scene_written"), Plain, Ui),
    ("channelNamesWritten", At("app.channel_names_written"), Plain, Ui),
    ("masterChainAddedDevices", At("app.masterchain_devices"), Plain, Ui),
    ("masterChainDeviceNames", At("app.masterchain_device_names"), Plain, Ui),
    ("eqProfiles", At("effects.eq_settings"), Json, Current),
    ("showGainStaging", At("effects.show_gain_staging"), Plain, Settings),
    ("hideNonAudioJSFX", At("effects.hide_non_audio_jsfx"), Plain, Settings),
    ("hideGraphicsOnlyJSFX", At("effects.hide_graphics_only_jsfx"), Plain, Settings),
    ("hideAppleAudioUnits", At("effects.hide_apple_audio_units"), Plain, Settings),
    ("effectsWindowCurveHeight", At("effects.eq_curve_height"), Plain, Settings),
    ("jsfxFolders", At("effects.jsfx_folders"), Plain, Settings),
    ("auFolders", At("effects.audio_unit_folders"), Plain, Settings),
    ("clapFolders", At("effects.clap_folders"), Plain, Settings),
    ("pluginFavorites", At("effects.favorites"), Plain, Settings),
    ("effectsDetailMode", At("effects.detail_mode"), Plain, Settings),
    ("effectsControlsCollapsed", At("effects.controls_collapsed"), Plain, Settings),
    ("auInterfaceScaling", At("effects.audio_unit_scaling"), Plain, Settings),
    ("auMoveInterfaces", At("effects.audio_unit_move_interfaces"), Plain, Settings),
    ("saveWindowsWithChains", At("chains.save_windows"), Plain, Settings),
    ("restoreWindowsWithChains", At("chains.restore_windows"), Plain, Settings),
    ("rackWindowsWithChains", At("chains.save_single_view"), Plain, Settings),
    ("chainsInReaper", At("chains.in_reaper_folder"), Plain, Settings),
    ("presetsInReaper", At("chains.presets_in_reaper_folder"), Plain, Settings),
    ("loadedChains", At("chains.loaded"), Json, Ui),
    ("effectChainsByDevice", Interface("chains"), Chains, Current),
    ("chainBypassByDevice", Interface("chain_bypass"), Plain, Current),
    ("chainAutoGainByDevice", Interface("auto_gain"), Plain, Current),
    ("startupChains", Interface("launch_chains"), Plain, Settings),
    ("auCrashedAtQuit", At("app.audio_unit_crashed_at_quit"), Plain, Ui),
    ("auReadingStateAtQuit", At("app.audio_unit_reading_at_quit"), Plain, Ui),
    ("menuSelectedSlots", At("app.menu_selected_effects"), Plain, Ui),
    ("inputMixes", At("mixer.mixes"), Chains, Current),
    ("sourceInputGains", At("mixer.input_gains_db"), Plain, Current),
    ("invertedSources", At("mixer.inverted_sources"), Plain, Current),
    ("defaultMixID", At("mixer.default_mix"), Plain, Ui),
    ("newAppMixIDs", At("mixer.new_applications_to"), Plain, Current),
    ("dockedMixID", At("mixer.docked_mix"), Plain, Current),
    ("mixerDocksDefaultMix", At("mixer.docks_default_mix"), Plain, Settings),
    ("mixerFaderShare", At("mixer.fader_share"), Plain, Settings),
    ("mixerShowsIdleDevices", At("mixer.show_idle_devices"), Plain, Settings),
    ("mixerShowsLoudness", At("mixer.show_loudness"), Plain, Settings),
    ("mixerShowsOutputs", At("mixer.show_outputs"), Plain, Settings),
    ("mixerStripWidths", At("mixer.strip_widths"), Plain, Ui),
    ("mixerHiddenViews", At("mixer.hidden_views"), Plain, Ui),
    ("mixerTab", At("mixer.tab"), Plain, Ui),
    ("appRules", At("rules"), Json, Settings),
    ("menuEffectsMode", At("display.menu_effects"), Plain, Settings),
    ("glassWindows", At("display.glass_windows"), Plain, Settings),
    ("minimalTitleBars", At("display.minimal_title_bars"), Plain, Settings),
    ("reduceGraphics", At("display.reduce_graphics"), Plain, Settings),
    ("meterFrameRate", At("display.meter_fps"), Plain, Settings),
    ("graphicsFrameRate", At("display.plugin_graphics_fps"), Plain, Settings),
    ("showPlacementInPluginWindows", At("windows.placement_controls"), Plain, Settings),
    ("pluginMinimalTitleBars", At("windows.plugin_minimal_title_bars"), Plain, Current),
    ("pluginWindowGainStaging", At("windows.plugin_gain_staging"), Plain, Current),
    ("pluginWindowPlacements", At("windows.plugin_placements"), Plain, Current),
    ("pluginWindowReflow", At("windows.plugin_reflow"), Plain, Current),
    ("rackInterfaceModes", At("windows.interface_modes"), Plain, Current),
    ("rackPlacements", At("windows.single_view_placements"), Plain, Current),
    ("openRacks", At("windows.open_single_views"), Plain, Current),
    ("singleViews", At("windows.single_views"), Json, Current),
    ("openPluginWindows", At("windows.open_plugin_windows"), Json, Current),
    ("overviewColumns", At("overview.columns"), Json, Current),
    ("overviewViews", At("overview.views"), Json, Current),
    ("overviewShowsMixer", At("overview.show_mixer"), Plain, Current),
    ("overviewMixerHeight", At("overview.mixer_height"), Plain, Current),
    ("overviewHotKey", At("general.overview_shortcut_enabled"), Plain, Settings),
    ("overviewShortcut", At("general.overview_shortcut"), Json, Settings),
    ("sceneIncludesWindows", At("scenes.include_windows"), Plain, Settings),
    ("sceneIncludesDisplay", At("scenes.include_display"), Plain, Settings),
    ("sceneSaveParts", At("scenes.save_parts"), Plain, Settings),
    ("sceneLoadParts", At("scenes.load_parts"), Plain, Settings),
    ("oscEnabled", At("remote.osc.enabled"), Plain, Settings),
    ("oscPort", At("remote.osc.port"), Plain, Settings),
    ("oscHost", At("remote.osc.feedback_host"), Plain, Settings),
    ("oscSendPort", At("remote.osc.feedback_port"), Plain, Settings),
    ("oscPatternFile", At("remote.osc.pattern_file"), Plain, Settings),
    ("midiEnabled", At("remote.midi.enabled"), Plain, Settings),
    ("midiInput", At("remote.midi.input"), Plain, Settings),
    ("midiOutput", At("remote.midi.output"), Plain, Settings),
];

fn field(key: &str) -> Option<&'static (&'static str, Place, Form, File)> {
    FIELDS.iter().find(|(k, ..)| *k == key)
}

fn get<'a>(object: &'a [(String, Opaque)], key: &str) -> Option<&'a Opaque> {
    object.iter().find(|(k, _)| k == key).map(|(_, v)| v)
}

/// Sets `value` at `path` in `object` (making the tables on the way).
fn set(object: &mut Vec<(String, Opaque)>, path: &[&str], value: Opaque) {
    let Some((first, rest)) = path.split_first() else { return };
    let index = match object.iter().position(|(k, _)| k == first) {
        Some(i) => i,
        None => {
            object.push((first.to_string(), Opaque::Object(Vec::new())));
            object.len() - 1
        }
    };
    if rest.is_empty() {
        object[index].1 = value;
        return;
    }
    if !matches!(object[index].1, Opaque::Object(_)) {
        object[index].1 = Opaque::Object(Vec::new());
    }
    if let Opaque::Object(nested) = &mut object[index].1 {
        set(nested, rest, value);
    }
}

fn value_at<'a>(object: &'a Opaque, path: &[&str]) -> Option<&'a Opaque> {
    path.iter().try_fold(object, |o, key| o.get(key))
}

fn number(value: Option<&Opaque>) -> Option<f64> {
    match value? {
        Opaque::Int(i) => Some(*i as f64),
        Opaque::UInt(u) => Some(*u as f64),
        Opaque::Float(f) => Some(*f),
        _ => None,
    }
}

fn boolean(value: Option<&Opaque>, default: bool) -> bool {
    match value {
        Some(Opaque::Bool(b)) => *b,
        _ => default,
    }
}

// MARK: Plugin states and readable chains

fn base64_decode(text: &str) -> Option<Vec<u8>> {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = Vec::with_capacity(text.len() * 3 / 4);
    let (mut buffer, mut bits) = (0u32, 0);
    for byte in text.bytes().filter(|b| !b.is_ascii_whitespace()) {
        if byte == b'=' {
            break;
        }
        let value = TABLE.iter().position(|&c| c == byte)? as u32;
        buffer = (buffer << 6) | value;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8);
        }
    }
    Some(out)
}

/// FNV-1a: names a state file by its content.
fn content_hash(data: &[u8]) -> String {
    let hash = data.iter().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ u64::from(*b)).wrapping_mul(0x0100_0000_01b3));
    format!("{:08x}", hash >> 32)
}

/// Writes plugins' states into `plugin-states` and makes the chains readable.
struct Chains<'a> {
    folder: &'a Path,
    /// Not writing (tests).
    dry: bool,
}

impl Chains<'_> {
    fn state_file(&self, base64: &str, name: &str, ext: &str) -> Option<Opaque> {
        let data = base64_decode(base64)?;
        let clean: String = name.chars().map(|c| if "/:\\".contains(c) { '-' } else { c }).collect();
        let file = format!("{}-{}.{ext}", clean.trim(), content_hash(&data));
        if !self.dry {
            let dir = self.folder.join(STATES);
            std::fs::create_dir_all(&dir).ok()?;
            let path = dir.join(&file);
            if !path.exists() {
                std::fs::write(path, &data).ok()?;
            }
        }
        Some(Opaque::Str(format!("{STATES}/{file}")))
    }

    /// A CLAP effect: its values (`{"7": 0.25}`) as a list, its state as a file.
    fn readable_clap(&self, clap: &[(String, Opaque)]) -> Opaque {
        let name = match get(clap, "name") {
            Some(Opaque::Str(s)) => s.clone(),
            _ => "CLAP".into(),
        };
        Opaque::Object(
            clap.iter()
                .map(|(k, v)| match (k.as_str(), v) {
                    ("params", Opaque::Object(values)) => {
                        let mut list: Vec<(i64, Opaque)> = values
                            .iter()
                            .filter_map(|(id, value)| {
                                let id: i64 = id.parse().ok()?;
                                Some((id, Opaque::Object(vec![("id".into(), Opaque::Int(id)), ("value".into(), value.clone())])))
                            })
                            .collect();
                        list.sort_by_key(|(id, _)| *id);
                        (k.clone(), Opaque::Array(list.into_iter().map(|(_, p)| p).collect()))
                    }
                    ("state", Opaque::Str(b64)) => (k.clone(), self.state_file(b64, &name, "clapstate").unwrap_or_else(|| v.clone())),
                    _ => (k.clone(), v.clone()),
                })
                .collect(),
        )
    }

    /// A JSON value (the app's chains, wherever they are) as version 3 has it.
    fn readable(&self, value: &Opaque) -> Opaque {
        match value {
            Opaque::Array(items) => Opaque::Array(items.iter().map(|v| self.readable(v)).collect()),
            Opaque::Object(entries) => Opaque::Object(
                entries
                    .iter()
                    .map(|(key, nested)| {
                        let new = match (key.as_str(), nested) {
                            ("jsfx", Opaque::Object(jsfx)) => readable_jsfx(jsfx),
                            ("clap", Opaque::Object(clap)) => self.readable_clap(clap),
                            ("audioUnit", Opaque::Object(unit)) => {
                                let name = get(unit, "_0").and_then(|c| c.get("name")).and_then(|n| match n {
                                    Opaque::Str(s) => Some(s.clone()),
                                    _ => None,
                                });
                                Opaque::Object(
                                    unit.iter()
                                        .map(|(k, v)| match (k.as_str(), v) {
                                            ("state", Opaque::Str(b64)) => (
                                                k.clone(),
                                                self.state_file(b64, name.as_deref().unwrap_or("Audio Unit"), "aupreset").unwrap_or_else(|| v.clone()),
                                            ),
                                            _ => (k.clone(), v.clone()),
                                        })
                                        .collect(),
                                )
                            }
                            ("jsfxData", Opaque::Str(b64)) => self.state_file(b64, "JSFX", "jsfxdata").unwrap_or_else(|| nested.clone()),
                            _ => self.readable(nested),
                        };
                        (key.clone(), new)
                    })
                    .collect(),
            ),
            other => other.clone(),
        }
    }
}

/// A JSFX's sliders (`[index, value, index, value …]`) as a list.
fn readable_jsfx(jsfx: &[(String, Opaque)]) -> Opaque {
    let mut out: Vec<(String, Opaque)> = jsfx.iter().filter(|(k, _)| k != "sliders").cloned().collect();
    if let Some(Opaque::Array(flat)) = get(jsfx, "sliders") {
        let mut params: Vec<(i64, Opaque)> = flat
            .chunks(2)
            .filter_map(|pair| match pair {
                [index, value] => {
                    let index = number(Some(index))? as i64;
                    number(Some(value))?;
                    Some((index, Opaque::Object(vec![("slider".into(), Opaque::Int(index)), ("value".into(), value.clone())])))
                }
                _ => None,
            })
            .collect();
        params.sort_by_key(|(i, _)| *i);
        out.push(("params".into(), Opaque::Array(params.into_iter().map(|(_, p)| p).collect())));
    }
    Opaque::Object(out)
}

// MARK: Settings

/// A value of a version 1 file as version 3 holds it (None: nothing to write).
fn convert(form: Form, value: &Opaque, chains: &Chains) -> Option<Opaque> {
    if matches!(value, Opaque::Null) {
        return None;
    }
    Some(match form {
        // JSON data was in the old file as itself already (listed in `jsonData`)
        Plain | Json => value.clone(),
        Chains => chains.readable(value),
        OutputVolumes => {
            let Opaque::Array(pairs) = value else { return None };
            Opaque::Array(
                pairs
                    .iter()
                    .map(|pair| {
                        let Opaque::Object(pair) = pair else { return Opaque::Null };
                        let level = number(get(pair, "level")).unwrap_or(1.0).clamp(0.0, 1.0);
                        let gain = level * level;
                        let db = if gain > 0.0 { (20.0 * gain.log10() * 100.0).round() / 100.0 } else { SILENCE_DB };
                        Opaque::Object(vec![
                            ("volume_db".into(), Opaque::Float(db)),
                            ("muted".into(), Opaque::Bool(boolean(get(pair, "muted"), false))),
                            ("volume_keys".into(), Opaque::Bool(boolean(get(pair, "followsVolumeKeys"), true))),
                            ("mono".into(), Opaque::Bool(boolean(get(pair, "mono"), false))),
                        ])
                    })
                    .collect(),
            )
        }
        Language => match value {
            Opaque::Array(list) => list.first().cloned().unwrap_or(Opaque::Str(String::new())),
            other => other.clone(),
        },
    })
}

/// The paths listed under `list` (`jsonData` / `base64Data`) that start at one of `keys`.
fn paths_for(old: &[(String, Opaque)], list: &str, keys: &[String]) -> Option<Opaque> {
    let Some(Opaque::Array(paths)) = get(old, list) else { return None };
    let kept: Vec<Opaque> = paths
        .iter()
        .filter(|p| matches!(p, Opaque::Array(parts) if matches!(parts.first(), Some(Opaque::Str(s)) if keys.contains(s))))
        .cloned()
        .collect();
    (!kept.is_empty()).then_some(Opaque::Array(kept))
}

fn format_version(settings: &Opaque) -> i64 {
    number(settings.get("version")).map_or(1, |v| v as i64)
}

fn new_file() -> Vec<(String, Opaque)> {
    vec![("version".to_string(), Opaque::Int(VERSION))]
}

/// Version 1 (flat) settings as version 3's files hold them.
fn from_v1(old: &[(String, Opaque)], chains: &Chains) -> [Vec<(String, Opaque)>; 3] {
    let mut files = [new_file(), new_file(), new_file()];
    let mut other = Vec::new();
    for (key, value) in old {
        if key == "jsonData" || key == "base64Data" {
            continue;
        }
        match field(key) {
            Some((_, At(path), form, file)) => {
                if let Some(v) = convert(*form, value, chains) {
                    set(&mut files[*file as usize], &path.split('.').collect::<Vec<_>>(), v);
                }
            }
            Some((_, Interface(name), form, file)) => {
                let Opaque::Object(table) = value else { continue };
                for (id, value) in table {
                    if let Some(v) = convert(*form, value, chains) {
                        set(&mut files[*file as usize], &["interfaces", id, name], v);
                    }
                }
            }
            None => other.push((key.clone(), value.clone())),
        }
    }
    if !other.is_empty() {
        let keys: Vec<String> = other.iter().map(|(k, _)| k.clone()).collect();
        for list in ["jsonData", "base64Data"] {
            if let Some(paths) = paths_for(old, list, &keys) {
                other.push((list.into(), paths));
            }
        }
        files[Settings as usize].push(("other".into(), Opaque::Object(other)));
    }
    files
}

/// Where version 2 had a path of version 3 (its bookkeeping was under `state`).
fn v2_path(path: &str) -> String {
    path.strip_prefix("app.").map_or_else(|| path.to_string(), |rest| format!("state.{rest}"))
}

/// Version 2 (grouped, one file) settings as version 3's files hold them.
fn from_v2(old: &Opaque, chains: &Chains) -> [Vec<(String, Opaque)>; 3] {
    let mut files = [new_file(), new_file(), new_file()];
    for (_, place, form, file) in FIELDS {
        let target = &mut files[*file as usize];
        let fix = |v: &Opaque| if *form == Chains { chains.readable(v) } else { v.clone() };
        match place {
            At(path) => {
                let old_path = v2_path(path);
                if let Some(v) = value_at(old, &old_path.split('.').collect::<Vec<_>>()) {
                    set(target, &path.split('.').collect::<Vec<_>>(), fix(v));
                }
            }
            Interface(name) => {
                if let Some(Opaque::Object(interfaces)) = old.get("interfaces") {
                    for (id, block) in interfaces {
                        if let Some(v) = block.get(name) {
                            set(target, &["interfaces", id, name], fix(v));
                        }
                    }
                }
            }
        }
    }
    if let Some(other) = old.get("other") {
        files[Settings as usize].push(("other".into(), other.clone()));
    }
    files
}

/// The three files' texts from settings.cson's (None: already version 3).
fn convert_settings(text: &str, chains: &Chains) -> Result<Option<[String; 3]>, String> {
    let settings: Opaque = json::from_str(text).map_err(|e| e.to_string())?;
    let files = match format_version(&settings) {
        v if v >= VERSION => return Ok(None),
        2 => from_v2(&settings, chains),
        _ => {
            let Opaque::Object(old) = &settings else { return Err("not a table of settings".into()) };
            from_v1(old, chains)
        }
    };
    let [a, b, c] = files.map(|f| json::to_cson(&Opaque::Object(f)).map_err(|e| e.to_string()));
    Ok(Some([a?, b?, c?]))
}

// MARK: Scenes

/// A scene's new text: chains readable, settings in version 3's layout (None: nothing to
/// change). The rest stays as written (comments too).
fn convert_scene(text: &str, chains: &Chains) -> Result<Option<String>, String> {
    let original: Opaque = json::from_str(text).map_err(|e| e.to_string())?;
    let Opaque::Object(entries) = chains.readable(&original) else { return Err("not a scene".into()) };
    let mut scene: Vec<(String, Opaque)> = entries;
    if let Some(index) = scene.iter().position(|(k, _)| k == "allSettings") {
        let settings = &scene[index].1;
        let new = match format_version(settings) {
            v if v >= VERSION => None,
            2 => Some(from_v2(settings, chains)),
            _ => match settings {
                Opaque::Object(old) => Some(from_v1(old, chains)),
                _ => None,
            },
        };
        if let Some([settings, ..]) = new {
            scene[index].1 = Opaque::Object(settings);
        }
    }
    let scene = Opaque::Object(scene);
    if json::to_cson(&scene).ok() == json::to_cson(&original).ok() {
        return Ok(None);
    }
    json::cson_file(Some(text), &scene).map(Some).map_err(|e| e.to_string())
}

// MARK: Files

fn backup(path: &Path, backup: &Path, text: &str) -> Result<(), String> {
    std::fs::create_dir_all(backup).map_err(|e| e.to_string())?;
    let copy = backup.join(path.file_name().unwrap_or_default());
    if !copy.exists() {
        std::fs::write(&copy, text).map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn convert_folder(folder: &Path) -> Result<Vec<String>, String> {
    let backups = folder.join("backup-settings");
    let chains = Chains { folder, dry: false };
    let mut done = Vec::new();
    let settings = folder.join(File::Settings.name());
    if let Ok(text) = std::fs::read_to_string(&settings) {
        if let Some(texts) = convert_settings(&text, &chains)? {
            backup(&settings, &backups, &text)?;
            // what plays: the app writes current.mcscene from its own state at its next launch
            for (file, new) in File::ALL.iter().zip(texts).filter(|(f, _)| **f != Current) {
                let path = folder.join(file.name());
                if let Ok(old) = std::fs::read_to_string(&path) {
                    backup(&path, &backups, &old)?;
                }
                std::fs::write(&path, new).map_err(|e| format!("{}: {e}", file.name()))?;
            }
            done.push("settings.cson → settings.cson, ui-state.cson (MasterChain writes current.mcscene at its next launch)".into());
        }
    }
    let mut scenes: Vec<PathBuf> = std::fs::read_dir(folder.join("scenes"))
        .map(|entries| entries.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "mcscene")).collect())
        .unwrap_or_default();
    scenes.sort();
    for path in scenes {
        let name = format!("scenes/{}", path.file_name().unwrap_or_default().to_string_lossy());
        let text = std::fs::read_to_string(&path).map_err(|e| format!("{name}: {e}"))?;
        if let Some(new) = convert_scene(&text, &chains).map_err(|e| format!("{name}: {e}"))? {
            backup(&path, &backups.join("scenes"), &text)?;
            std::fs::write(&path, new).map_err(|e| format!("{name}: {e}"))?;
            done.push(name);
        }
    }
    Ok(done)
}

pub fn run(args: Vec<String>) -> ExitCode {
    let mut folder = None;
    for arg in args {
        match arg.as_str() {
            "-h" | "--help" => {
                println!("usage: masterchain-convert mac-settings [<folder>]   (default: ~/Library/Application Support/MasterChain)");
                return ExitCode::SUCCESS;
            }
            _ => folder = Some(PathBuf::from(arg)),
        }
    }
    let folder = folder.unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("Library/Application Support/MasterChain"));
    match convert_folder(&folder) {
        Ok(done) if done.is_empty() => {
            println!("{}: nothing to convert", folder.display());
            ExitCode::SUCCESS
        }
        Ok(done) => {
            for d in done {
                println!("converted {d}");
            }
            println!("old files kept in {}", folder.join("backup-settings").display());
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

    fn dry() -> Chains<'static> {
        Chains { folder: Path::new(""), dry: true }
    }

    const V1: &str = r#"{
        "AppleLanguages": ["de"],
        "realtimeBufferFrames": 128,
        "oscPort": 8000,
        "wasRunning": true,
        "routesByDevice": {"dev-1": [1, 2, -1], "AppleUSBAudioEngine:Focusrite:Scarlett 2i2:14200000:1,2": [0]},
        "pairVolumesByDevice": {"dev-1": [{"level": 0.5, "muted": true, "followsVolumeKeys": false, "mono": false}, {"level": 0}]},
        "effectChainsByDevice": {"dev-1": [[{"id": "x", "kind": {"jsfx": {"path": "a.jsfx", "sliders": [3, -12, 1, 0.5]}}, "jsfxData": "AAEC"},
                                       {"id": "y", "kind": {"audioUnit": {"_0": {"name": "Luft/ikus"}, "state": "AAEC"}}}]]},
        "inputMixes": [{"id": "a", "sources": [], "chains": [{"key": "k", "effects": [{"id": "z", "kind": {"clap": {"id": "org.x", "name": "X", "params": {"7": 0.25}, "state": "AAEC"}}}]}]}],
        "someNewKey": {"blob": {"x": 1}},
        "jsonData": [["inputMixes"], ["someNewKey", "blob"], ["pairVolumesByDevice", "dev-1"]]
    }"#;

    fn files(text: &str) -> [Opaque; 3] {
        convert_settings(text, &dry()).unwrap().unwrap().map(|t| json::from_str(&t).unwrap())
    }

    fn at<'a>(o: &'a Opaque, path: &str) -> Option<&'a Opaque> {
        value_at(o, &path.split('.').collect::<Vec<_>>())
    }

    #[test]
    fn version_1_into_three_files() {
        let [settings, current, ui] = files(V1);
        for f in [&settings, &current, &ui] {
            assert_eq!(number(f.get("version")), Some(3.0));
        }
        assert!(matches!(at(&settings, "general.language"), Some(Opaque::Str(s)) if s == "de"));
        assert_eq!(number(at(&settings, "audio.buffer_frames")), Some(128.0));
        assert_eq!(number(at(&settings, "remote.osc.port")), Some(8000.0));
        assert!(matches!(at(&ui, "app.was_running"), Some(Opaque::Bool(true))));
        let device = at(&current, "interfaces.dev-1").unwrap();
        assert!(matches!(device.get("routing"), Some(Opaque::Array(a)) if a.len() == 3));
        assert!(current.get("interfaces").and_then(|i| i.get("AppleUSBAudioEngine:Focusrite:Scarlett 2i2:14200000:1,2")).is_some());
        let Some(Opaque::Array(outputs)) = device.get("outputs") else { panic!("outputs") };
        assert_eq!(number(outputs[0].get("volume_db")), Some(-12.04)); // level 0.5 → gain 0.25
        assert_eq!(number(outputs[1].get("volume_db")), Some(SILENCE_DB));
        assert!(matches!(at(&current, "mixer.mixes"), Some(Opaque::Array(_))));
        assert!(settings.get("interfaces").is_none());
        // undeclared keys under settings' `other`, with their data list
        let other = settings.get("other").unwrap();
        assert!(other.get("someNewKey").is_some());
        assert!(matches!(other.get("jsonData"), Some(Opaque::Array(a)) if a.len() == 1));
    }

    #[test]
    fn chains_readable_states_as_files() {
        let [_, current, _] = files(V1);
        let Some(Opaque::Array(pairs)) = at(&current, "interfaces.dev-1.chains") else { panic!("chains") };
        let Opaque::Array(slots) = &pairs[0] else { panic!("pair") };
        let jsfx = at(&slots[0], "kind.jsfx").unwrap();
        assert!(jsfx.get("sliders").is_none());
        let Some(Opaque::Array(params)) = jsfx.get("params") else { panic!("params") };
        assert_eq!(number(params[0].get("slider")), Some(1.0)); // sorted by slider
        assert_eq!(number(params[1].get("value")), Some(-12.0));
        assert!(matches!(slots[0].get("jsfxData"), Some(Opaque::Str(s)) if s.starts_with("plugin-states/JSFX-") && s.ends_with(".jsfxdata")));
        let state = at(&slots[1], "kind.audioUnit.state");
        assert!(matches!(state, Some(Opaque::Str(s)) if s.starts_with("plugin-states/Luft-ikus-") && s.ends_with(".aupreset")), "{state:?}");
        let mixes = format!("{:?}", at(&current, "mixer.mixes"));
        assert!(mixes.contains("clapstate") && mixes.contains("Int(7)"), "{mixes}");
    }

    #[test]
    fn version_2_split_and_converted_files_stay() {
        let v2 = r#"
version: 2
audio: { buffer_frames: 64 }
state: { was_running: true }
windows: { reflow: true, plugin_reflow: true }
interfaces: { "dev": { routing: [1, 2], launch_scene: "Live.mcscene", chains: [[{ id: "x", kind: { jsfx: { path: "a", sliders: [0, 1] } } }]] } }
other: { foo: 1 }
"#;
        let [settings, current, ui] = files(v2);
        assert_eq!(number(at(&settings, "audio.buffer_frames")), Some(64.0));
        assert!(matches!(at(&settings, "interfaces.dev.launch_scene"), Some(Opaque::Str(_))));
        assert!(matches!(at(&current, "interfaces.dev.routing"), Some(Opaque::Array(_))));
        assert!(at(&current, "interfaces.dev.launch_scene").is_none());
        assert!(matches!(at(&ui, "app.was_running"), Some(Opaque::Bool(true))));
        assert!(matches!(at(&current, "windows.plugin_reflow"), Some(Opaque::Bool(true))));
        assert!(at(&ui, "windows").is_none());
        assert!(at(&settings, "other.foo").is_some());
        let Some(Opaque::Array(pairs)) = at(&current, "interfaces.dev.chains") else { panic!("chains") };
        assert!(format!("{:?}", pairs).contains("params"));
        let text = json::to_cson(&settings).unwrap();
        assert!(convert_settings(&text, &dry()).unwrap().is_none());
    }

    #[test]
    fn scene_chains_and_settings_converted_rest_kept() {
        let scene = "# my scene\nname: \"Live\"\nchains: [{ name: \"A\", slots: [{ effect: { jsfx: { path: \"a\", sliders: [2, 3] } } }] }]\nallSettings: {\n  oscPort: 9000\n}\n";
        let text = convert_scene(scene, &dry()).unwrap().unwrap();
        assert!(text.contains("# my scene"));
        let new: Opaque = json::from_str(&text).unwrap();
        let settings = new.get("allSettings").unwrap();
        assert_eq!(number(at(settings, "remote.osc.port")), Some(9000.0));
        assert_eq!(number(settings.get("version")), Some(3.0));
        assert!(text.contains("params"));
        assert!(convert_scene(&text, &dry()).unwrap().is_none());
        assert!(convert_scene("name: \"x\"\n", &dry()).unwrap().is_none());
    }

    #[test]
    fn base64_and_names() {
        assert_eq!(base64_decode("aGVsbG8=").unwrap(), b"hello");
        assert_eq!(content_hash(b"a"), content_hash(b"a"));
        assert_ne!(content_hash(b"a"), content_hash(b"b"));
    }
}
