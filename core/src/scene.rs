//! Scenes (`.mcscene`): the whole setup in one file, compatible with the macOS app.

use crate::chain::{ChainPreset, Slot};
use crate::json::{self, Opaque};
use crate::volume::PairVolume;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const FILE_EXTENSION: &str = "mcscene";

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Scene {
    #[serde(default = "one")]
    pub version: i64,
    pub name: String,
    #[serde(default)]
    pub device_name: String,
    /// Source per output channel (`ChannelSource` raw values).
    pub routes: Vec<i64>,
    pub volumes: Vec<PairVolume>,
    pub chains: Vec<ChainPreset>,
    #[serde(default)]
    pub chain_bypassed: Vec<bool>,
    #[serde(default)]
    pub auto_gain: Vec<bool>,
    #[serde(default)]
    pub color_coding: bool,
    #[serde(default)]
    pub pair_colors: BTreeMap<String, String>,
    /// The macOS app's rack windows and display settings; kept as is.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub racks: Option<Opaque>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display: Option<Opaque>,
    /// The macOS app's choice of whose output it captures; kept as is.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub capture: Option<Opaque>,
    /// The macOS app's input mixer (mixes, stereo mix, sources' chains); kept as is.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mixer: Option<Opaque>,
    /// More of the macOS app's scene, kept as is: its settings (and whether the scene holds only
    /// them), the parts it holds, its overview window, your names for the channels.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub settings: Option<Opaque>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub settings_only: Option<Opaque>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parts: Option<Opaque>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub overview: Option<Opaque>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub channel_names: Option<Opaque>,
    /// What the macOS app notes beside what plays (the current scene's `state`), and what it starts
    /// with (`launch`: the scene and chains loaded at launch); kept as is.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub state: Option<Opaque>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub launch: Option<Opaque>,
    /// Every setting no other part holds (Mac: the settings file's keys; Linux: its settings):
    /// with it, a scene is the program's whole state. Each system takes the keys it knows.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub all_settings: Option<Opaque>,
    /// Where each pair plays: on Linux the device it plays on; the macOS app notes there where
    /// its outputs played, and puts outputs without an interface on one of that name.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub outputs: Vec<OutputTarget>,
}

/// Where a pair plays: the system output (the device that was the default output before
/// MasterChain), or a device's channel pair.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputTarget {
    /// The device (as PipeWire/JACK names it); empty: the system output.
    #[serde(default)]
    pub device: String,
    /// Its first channel (0-based): 0 → 1/2, 2 → 3/4, …
    #[serde(default)]
    pub channel: usize,
}

impl OutputTarget {
    pub fn system() -> Self {
        Self::default()
    }

    pub fn is_system(&self) -> bool {
        self.device.is_empty()
    }
}

fn one() -> i64 {
    1
}

/// A scene file's text as a scene: chains the macOS app wrote readable (`readable`) are read
/// too, their state files beside the scenes folder.
pub fn from_file_text(text: &str, path: &std::path::Path) -> Result<Scene, json::Error> {
    let mut value: Opaque = json::from_str(text)?;
    let folder = path.parent().unwrap_or(std::path::Path::new("."));
    crate::readable::from_file(&mut value, crate::readable::base_for(folder), &crate::readable::Names::default());
    value.decode()
}

/// Settings taken from a scene into `current` (both as plain values): only the keys `current`
/// has (the other system's keys are left out); the rest stays.
pub fn overlay_settings(current: &Opaque, scene: &Opaque) -> Opaque {
    let (Opaque::Object(mine), Opaque::Object(theirs)) = (current, scene) else { return current.clone() };
    Opaque::Object(
        mine.iter()
            .map(|(key, value)| (key.clone(), theirs.iter().find(|(k, _)| k == key).map_or_else(|| value.clone(), |(_, v)| v.clone())))
            .collect(),
    )
}

impl Scene {
    pub fn file_name(name: &str) -> String {
        crate::rpl::file_name(name, "Scene", FILE_EXTENSION)
    }

    /// Effects left out when reading (kinds this version doesn't know), over all chains.
    pub fn skipped_in(text: &str) -> usize {
        cson_edit::parse(text).map_or(0, |doc| {
            json::array(doc.root(), "chains").iter().map(|chain| json::undecodable::<Slot>(chain, "slots")).sum()
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_from_a_scene_only_where_known() {
        let current: Opaque = json::from_str(r#"{"makeDefault": true, "rules": [], "appearance": {"glass": true}}"#).unwrap();
        let scene: Opaque = json::from_str(r#"{"makeDefault": false, "oscPort": 8000, "rules": [{"app": "x"}]}"#).unwrap();
        let got = overlay_settings(&current, &scene);
        assert_eq!(got.get("makeDefault"), Some(&Opaque::Bool(false)));
        assert!(got.get("oscPort").is_none());
        assert_eq!(got.get("appearance"), current.get("appearance"));
    }

    #[test]
    fn reads_a_mac_scene() {
        let json = r#"{"version":1,"name":"Live","deviceName":"Scarlett","routes":[1,2,1,2],"follows":[-1,0],
            "volumes":[{"level":1,"muted":false,"followsVolumeKeys":true},{"level":0.5,"muted":true,"followsVolumeKeys":false}],
            "chains":[{"version":1,"name":"1/2","slots":[{"effect":{"au9":{}},"bypassed":false,"inputGain":0,"outputGain":0}]},{"version":1,"name":"3/4","slots":[]}],
            "chainBypassed":[false,true],"autoGain":[true,false],"colorCoding":true,"pairColors":{"0":"orange"},
            "display":{"glassWindows":true}}"#;
        let scene: Scene = json::from_str(json).unwrap();
        assert!(scene.volumes[1].muted);
        assert_eq!(scene.chains[0].slots.len(), 0);
        assert_eq!(Scene::skipped_in(json), 1);
        assert!(json::to_string(&scene).unwrap().contains("glassWindows"));
        assert_eq!(Scene::file_name("Live"), "Live.mcscene");
    }
}
