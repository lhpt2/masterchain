//! macOS: the settings file was a flat list of the app's internal keys; now it is grouped by
//! subject with readable names (`version: 2`), and the app leaves a file of the earlier format
//! alone. This converts `settings.cson` and the scenes' settings (`allSettings`), keeping copies
//! of the old files in `backup-settings-v1`.
//!
//! Usage: `convert-mac-settings [<folder>]` (default: ~/Library/Application Support/MasterChain).
//! Quit MasterChain first. Files already converted stay as they are.
//!
//! The table below is where each internal key goes – the same as the app's `settingFields`
//! (next to its state classes) at the time of the change; a one-off, so it isn't kept in step.

use masterchain_core::json::{self, Opaque};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

const VERSION: i64 = 2;
/// Volumes at or below this are silence.
const SILENCE_DB: f64 = -150.0;

enum Place {
    Path(&'static str),
    Interface(&'static str),
}
use Place::{Interface, Path as At};

#[derive(Clone, Copy)]
enum Form {
    Plain,
    Json,
    OutputVolumes,
    Language,
}
use Form::*;

#[rustfmt::skip]
const FIELDS: &[(&str, Place, Form)] = &[
    ("AppleLanguages", At("general.language"), Language),
    ("volumeKeysEnabled", At("general.volume_keys"), Plain),
    ("volumeKeysChangeIdleOutputs", At("general.volume_keys_change_idle_outputs"), Plain),
    ("dockQuitBehavior", At("general.dock_quit"), Plain),
    ("outputDeviceUID", At("audio.interface"), Plain),
    ("captureDevice", At("audio.capture"), Plain),
    ("realtimeMode", At("audio.realtime_mode"), Plain),
    ("realtimeBufferFrames", At("audio.buffer_frames"), Plain),
    ("safetyMute", At("audio.safety_mute"), Plain),
    ("safetyLimitDB", At("audio.safety_limit_db"), Plain),
    ("sampleRateRestarts", At("audio.sample_rate_restarts"), Plain),
    ("interfaceCombination", At("audio.combined_interfaces"), Json),
    ("channelNames", At("audio.channel_names"), Plain),
    ("channelNamesToDevice", At("audio.write_channel_names"), Plain),
    ("routingShowsAllOutputs", At("routing.show_all_outputs"), Plain),
    ("routingMatrixSinglePoints", At("routing.single_points"), Plain),
    ("colorCodePairs", At("colors.color_coding"), Plain),
    ("distinctColors", At("colors.distinct"), Plain),
    ("pairColors", At("colors.chosen"), Plain),
    ("routesByDevice", Interface("routing"), Plain),
    ("pairVolumesByDevice", Interface("outputs"), OutputVolumes),
    ("currentStatesByDevice", Interface("current_scene"), Plain),
    ("startupStatesByDevice", Interface("launch_scene"), Plain),
    ("sceneFingerprintsByDevice", Interface("scene_fingerprint"), Plain),
    ("wasRunning", At("state.was_running"), Plain),
    ("channelNamesWritten", At("state.channel_names_written"), Plain),
    ("masterChainAddedDevices", At("state.masterchain_devices"), Plain),
    ("masterChainDeviceNames", At("state.masterchain_device_names"), Plain),
    ("eqProfiles", At("effects.eq_settings"), Json),
    ("showGainStaging", At("effects.show_gain_staging"), Plain),
    ("hideNonAudioJSFX", At("effects.hide_non_audio_jsfx"), Plain),
    ("hideGraphicsOnlyJSFX", At("effects.hide_graphics_only_jsfx"), Plain),
    ("hideAppleAudioUnits", At("effects.hide_apple_audio_units"), Plain),
    ("effectsWindowCurveHeight", At("effects.eq_curve_height"), Plain),
    ("jsfxFolders", At("effects.jsfx_folders"), Plain),
    ("auFolders", At("effects.audio_unit_folders"), Plain),
    ("pluginFavorites", At("effects.favorites"), Plain),
    ("effectsDetailMode", At("effects.detail_mode"), Plain),
    ("effectsControlsCollapsed", At("effects.controls_collapsed"), Plain),
    ("auInterfaceScaling", At("effects.audio_unit_scaling"), Plain),
    ("auMoveInterfaces", At("effects.audio_unit_move_interfaces"), Plain),
    ("saveWindowsWithChains", At("chains.save_windows"), Plain),
    ("restoreWindowsWithChains", At("chains.restore_windows"), Plain),
    ("rackWindowsWithChains", At("chains.save_single_view"), Plain),
    ("chainsInReaper", At("chains.in_reaper_folder"), Plain),
    ("presetsInReaper", At("chains.presets_in_reaper_folder"), Plain),
    ("loadedChains", At("chains.loaded"), Json),
    ("effectChainsByDevice", Interface("chains"), Json),
    ("chainBypassByDevice", Interface("chain_bypass"), Plain),
    ("chainAutoGainByDevice", Interface("auto_gain"), Plain),
    ("startupChains", Interface("launch_chains"), Plain),
    ("auCrashedAtQuit", At("state.audio_unit_crashed_at_quit"), Plain),
    ("auReadingStateAtQuit", At("state.audio_unit_reading_at_quit"), Plain),
    ("menuSelectedSlots", At("state.menu_selected_effects"), Plain),
    ("inputMixes", At("mixer.mixes"), Json),
    ("sourceInputGains", At("mixer.input_gains_db"), Plain),
    ("invertedSources", At("mixer.inverted_sources"), Plain),
    ("defaultMixID", At("mixer.default_mix"), Plain),
    ("newAppMixIDs", At("mixer.new_applications_to"), Plain),
    ("dockedMixID", At("mixer.docked_mix"), Plain),
    ("mixerDocksDefaultMix", At("mixer.docks_default_mix"), Plain),
    ("mixerFaderShare", At("mixer.fader_share"), Plain),
    ("mixerShowsIdleDevices", At("mixer.show_idle_devices"), Plain),
    ("mixerShowsLoudness", At("mixer.show_loudness"), Plain),
    ("mixerShowsOutputs", At("mixer.show_outputs"), Plain),
    ("mixerStripWidths", At("mixer.strip_widths"), Plain),
    ("mixerHiddenViews", At("mixer.hidden_views"), Plain),
    ("mixerTab", At("mixer.tab"), Plain),
    ("appRules", At("rules"), Json),
    ("menuEffectsMode", At("display.menu_effects"), Plain),
    ("glassWindows", At("display.glass_windows"), Plain),
    ("minimalTitleBars", At("display.minimal_title_bars"), Plain),
    ("reduceGraphics", At("display.reduce_graphics"), Plain),
    ("meterFrameRate", At("display.meter_fps"), Plain),
    ("graphicsFrameRate", At("display.plugin_graphics_fps"), Plain),
    ("showPlacementInPluginWindows", At("windows.placement_controls"), Plain),
    ("pluginMinimalTitleBars", At("windows.plugin_minimal_title_bars"), Plain),
    ("pluginWindowGainStaging", At("windows.plugin_gain_staging"), Plain),
    ("pluginWindowPlacements", At("windows.plugin_placements"), Plain),
    ("pluginWindowReflow", At("windows.plugin_reflow"), Plain),
    ("rackInterfaceModes", At("windows.interface_modes"), Plain),
    ("rackPlacements", At("windows.single_view_placements"), Plain),
    ("openRacks", At("windows.open_single_views"), Plain),
    ("singleViews", At("windows.single_views"), Json),
    ("openPluginWindows", At("windows.open_plugin_windows"), Json),
    ("overviewColumns", At("overview.columns"), Json),
    ("overviewViews", At("overview.views"), Json),
    ("overviewShowsMixer", At("overview.show_mixer"), Plain),
    ("overviewMixerHeight", At("overview.mixer_height"), Plain),
    ("overviewHotKey", At("general.overview_shortcut_enabled"), Plain),
    ("overviewShortcut", At("general.overview_shortcut"), Json),
    ("sceneIncludesWindows", At("scenes.include_windows"), Plain),
    ("sceneIncludesDisplay", At("scenes.include_display"), Plain),
    ("sceneSaveParts", At("scenes.save_parts"), Plain),
    ("sceneLoadParts", At("scenes.load_parts"), Plain),
    ("oscEnabled", At("remote.osc.enabled"), Plain),
    ("oscPort", At("remote.osc.port"), Plain),
    ("oscHost", At("remote.osc.feedback_host"), Plain),
    ("oscSendPort", At("remote.osc.feedback_port"), Plain),
    ("oscPatternFile", At("remote.osc.pattern_file"), Plain),
    ("midiEnabled", At("remote.midi.enabled"), Plain),
    ("midiInput", At("remote.midi.input"), Plain),
    ("midiOutput", At("remote.midi.output"), Plain),
];

fn field(key: &str) -> Option<&'static (&'static str, Place, Form)> {
    FIELDS.iter().find(|(k, _, _)| *k == key)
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

/// A value of the old file as the new one holds it (None: nothing to write).
fn convert(form: Form, value: &Opaque) -> Option<Opaque> {
    if matches!(value, Opaque::Null) {
        return None;
    }
    Some(match form {
        // JSON data was in the old file as itself already (listed in `jsonData`)
        Plain | Json => value.clone(),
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

fn is_converted(settings: &Opaque) -> bool {
    number(settings.get("version")).is_some_and(|v| v as i64 >= VERSION)
}

/// Old (flat) settings grouped as version 2 has them.
fn grouped(old: &[(String, Opaque)]) -> Opaque {
    let mut file = vec![("version".to_string(), Opaque::Int(VERSION))];
    let mut other = Vec::new();
    for (key, value) in old {
        if key == "jsonData" || key == "base64Data" {
            continue;
        }
        match field(key) {
            Some((_, At(path), form)) => {
                if let Some(v) = convert(*form, value) {
                    set(&mut file, &path.split('.').collect::<Vec<_>>(), v);
                }
            }
            Some((_, Interface(name), form)) => {
                let Opaque::Object(table) = value else { continue };
                for (id, value) in table {
                    if let Some(v) = convert(*form, value) {
                        set(&mut file, &["interfaces", id, name], v);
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
        file.push(("other".into(), Opaque::Object(other)));
    }
    Opaque::Object(file)
}

/// The settings file's new text (None: already converted).
fn convert_settings(text: &str) -> Result<Option<String>, String> {
    let settings: Opaque = json::from_str(text).map_err(|e| e.to_string())?;
    if is_converted(&settings) {
        return Ok(None);
    }
    let Opaque::Object(old) = &settings else { return Err("not a table of settings".into()) };
    json::to_cson(&grouped(old)).map(Some).map_err(|e| e.to_string())
}

/// A scene's new text, its settings converted (None: none, or already converted). The rest of
/// the scene stays as written (comments too).
fn convert_scene(text: &str) -> Result<Option<String>, String> {
    let Opaque::Object(mut scene) = json::from_str::<Opaque>(text).map_err(|e| e.to_string())? else {
        return Err("not a scene".into());
    };
    let Some(index) = scene.iter().position(|(k, _)| k == "allSettings") else { return Ok(None) };
    let settings = &scene[index].1;
    if is_converted(settings) {
        return Ok(None);
    }
    let Opaque::Object(old) = settings else { return Ok(None) };
    scene[index].1 = grouped(old);
    let scene = Opaque::Object(scene);
    json::cson_file(Some(text), &scene).map(Some).map_err(|e| e.to_string())
}

/// Converts the file at `path` with `convert`, its old text copied into `backup` first.
fn convert_file(path: &Path, backup: &Path, convert: fn(&str) -> Result<Option<String>, String>) -> Result<bool, String> {
    let text = std::fs::read_to_string(path).map_err(|e| e.to_string())?;
    let Some(new) = convert(&text)? else { return Ok(false) };
    std::fs::create_dir_all(backup).map_err(|e| e.to_string())?;
    let copy = backup.join(path.file_name().unwrap_or_default());
    if !copy.exists() {
        std::fs::write(&copy, &text).map_err(|e| e.to_string())?;
    }
    std::fs::write(path, new).map_err(|e| e.to_string())?;
    Ok(true)
}

fn main() -> ExitCode {
    let mut folder = None;
    for arg in std::env::args().skip(1) {
        match arg.as_str() {
            "-h" | "--help" => {
                println!("usage: convert-mac-settings [<folder>]   (default: ~/Library/Application Support/MasterChain)");
                return ExitCode::SUCCESS;
            }
            _ => folder = Some(PathBuf::from(arg)),
        }
    }
    let folder = folder.unwrap_or_else(|| PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join("Library/Application Support/MasterChain"));
    let backup = folder.join("backup-settings-v1");
    let mut failed = false;
    let mut report = |name: String, result: Result<bool, String>| match result {
        Ok(true) => println!("converted {name}"),
        Ok(false) => {}
        Err(e) => {
            eprintln!("{name}: {e}");
            failed = true;
        }
    };
    let settings = folder.join("settings.cson");
    if settings.exists() {
        report("settings.cson".into(), convert_file(&settings, &backup, convert_settings));
    } else {
        println!("{}: no settings.cson", folder.display());
    }
    let scenes = folder.join("scenes");
    let mut files: Vec<PathBuf> = std::fs::read_dir(&scenes)
        .map(|entries| entries.flatten().map(|e| e.path()).filter(|p| p.extension().is_some_and(|x| x == "mcscene")).collect())
        .unwrap_or_default();
    files.sort();
    let scene_backup = backup.join("scenes");
    for file in files {
        let name = format!("scenes/{}", file.file_name().unwrap_or_default().to_string_lossy());
        report(name, convert_file(&file, &scene_backup, convert_scene));
    }
    if failed {
        ExitCode::FAILURE
    } else {
        println!("old files kept in {}", backup.display());
        ExitCode::SUCCESS
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const OLD: &str = r#"{
        "AppleLanguages": ["de"],
        "realtimeBufferFrames": 128,
        "oscPort": 8000,
        "routesByDevice": {"dev-1": [1, 2, -1], "AppleUSBAudioEngine:Focusrite:Scarlett 2i2:14200000:1,2": [0]},
        "pairVolumesByDevice": {"dev-1": [{"level": 0.5, "muted": true, "followsVolumeKeys": false, "mono": false}, {"level": 0}]},
        "inputMixes": [{"id": "a", "name": "Mix"}],
        "someNewKey": {"blob": {"x": 1}},
        "jsonData": [["inputMixes"], ["someNewKey", "blob"], ["pairVolumesByDevice", "dev-1"]]
    }"#;

    #[test]
    fn settings_grouped_with_readable_names() {
        let text = convert_settings(OLD).unwrap().unwrap();
        let new: Opaque = json::from_str(&text).unwrap();
        assert_eq!(number(new.get("version")), Some(2.0));
        assert!(matches!(new.get("general").and_then(|g| g.get("language")), Some(Opaque::Str(s)) if s == "de"));
        assert_eq!(number(new.get("audio").and_then(|a| a.get("buffer_frames"))), Some(128.0));
        assert_eq!(number(new.get("remote").and_then(|r| r.get("osc")).and_then(|o| o.get("port"))), Some(8000.0));
        let device = new.get("interfaces").and_then(|i| i.get("dev-1")).unwrap();
        assert!(matches!(device.get("routing"), Some(Opaque::Array(a)) if a.len() == 3));
        // interface IDs as they are (quoted where they must be)
        assert!(new.get("interfaces").and_then(|i| i.get("AppleUSBAudioEngine:Focusrite:Scarlett 2i2:14200000:1,2")).is_some());
        let Some(Opaque::Array(outputs)) = device.get("outputs") else { panic!("outputs") };
        // level 0.5 → gain 0.25 → -12.04 dB
        assert_eq!(number(outputs[0].get("volume_db")), Some(-12.04));
        assert!(matches!(outputs[0].get("volume_keys"), Some(Opaque::Bool(false))));
        assert_eq!(number(outputs[1].get("volume_db")), Some(SILENCE_DB));
        assert!(matches!(new.get("mixer").and_then(|m| m.get("mixes")), Some(Opaque::Array(_))));
        // undeclared keys under `other`, with their data list
        let other = new.get("other").unwrap();
        assert!(other.get("someNewKey").is_some());
        assert!(matches!(other.get("jsonData"), Some(Opaque::Array(a)) if a.len() == 1));
        assert!(new.get("jsonData").is_none());
    }

    #[test]
    fn converted_files_stay() {
        let text = convert_settings(OLD).unwrap().unwrap();
        assert!(convert_settings(&text).unwrap().is_none());
    }

    #[test]
    fn scene_settings_converted_rest_kept() {
        let scene = "# my scene\nname: \"Live\"\nallSettings: {\n  oscPort: 9000\n}\n";
        let text = convert_scene(scene).unwrap().unwrap();
        assert!(text.contains("# my scene"));
        let new: Opaque = json::from_str(&text).unwrap();
        let settings = new.get("allSettings").unwrap();
        assert_eq!(number(settings.get("remote").and_then(|r| r.get("osc")).and_then(|o| o.get("port"))), Some(9000.0));
        assert!(settings.get("oscPort").is_none());
        assert!(convert_scene(&text).unwrap().is_none());
        assert!(convert_scene("name: \"x\"\n").unwrap().is_none());
    }
}
