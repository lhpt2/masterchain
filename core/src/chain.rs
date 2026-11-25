//! Saved effect chains (`.msfxchain`), compatible with the macOS app: self-contained, EQ
//! settings embedded.

use crate::effects::{AuComponent, EffectKind, EffectSlot};
use crate::eq::EqProfile;
use crate::json::{self, deserialize_lossy, Opaque};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};
use uuid::Uuid;

pub const FILE_EXTENSION: &str = "msfxchain";

/// An effect as stored in a chain file.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Effect {
    Eq {
        #[serde(rename = "_0")]
        profile: EqProfile,
    },
    Jsfx {
        path: String,
        #[serde(default)]
        sliders: BTreeMap<u32, f64>,
    },
    AudioUnit {
        #[serde(rename = "_0")]
        component: AuComponent,
        #[serde(default, skip_serializing_if = "Option::is_none", with = "crate::effects::base64_opt")]
        state: Option<Vec<u8>>,
    },
    Lv2 {
        uri: String,
        #[serde(default)]
        name: String,
        #[serde(default)]
        controls: BTreeMap<String, f32>,
    },
    Clap {
        id: String,
        #[serde(default)]
        name: String,
        /// Parameter ID → value.
        #[serde(default)]
        params: BTreeMap<u32, f64>,
        /// The plugin's whole state (CLAP state extension), as base64.
        #[serde(default, skip_serializing_if = "Option::is_none", with = "crate::effects::base64_opt")]
        state: Option<Vec<u8>>,
    },
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Slot {
    pub effect: Effect,
    #[serde(default)]
    pub bypassed: bool,
    #[serde(default)]
    pub input_gain: f64,
    #[serde(default)]
    pub output_gain: f64,
    /// Dry/wet, 0 (dry) … 1 (wet); missing: wet.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wet: Option<f64>,
    /// The macOS app's window state for the effect; kept as is.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub window: Option<Opaque>,
    /// Size of the effect in the rack.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rack_zoom: Option<f64>,
    /// Linux: the plugin runs in a process of its own.
    #[serde(default, skip_serializing_if = "crate::effects::is_false")]
    pub separate_process: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ChainPreset {
    #[serde(default = "one")]
    pub version: i64,
    pub name: String,
    #[serde(deserialize_with = "deserialize_lossy")]
    pub slots: Vec<Slot>,
    /// The macOS app's rack window state; kept as is.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rack: Option<Opaque>,
}

fn one() -> i64 {
    1
}

impl ChainPreset {
    /// Captures a chain; EQ slots take a copy of their settings.
    pub fn capture(name: &str, chain: &[EffectSlot], profiles: &HashMap<Uuid, EqProfile>) -> Self {
        let slots = chain
            .iter()
            .filter_map(|slot| {
                let effect = match &slot.kind {
                    EffectKind::Eq { profile_id } => Effect::Eq { profile: profiles.get(profile_id)?.clone() },
                    EffectKind::Jsfx { path, sliders } => Effect::Jsfx { path: path.clone(), sliders: sliders.clone() },
                    EffectKind::AudioUnit { component, state } => {
                        Effect::AudioUnit { component: component.clone(), state: state.clone() }
                    }
                    EffectKind::Lv2 { uri, name, controls } => {
                        Effect::Lv2 { uri: uri.clone(), name: name.clone(), controls: controls.clone() }
                    }
                    EffectKind::Clap { id, name, params, state } => {
                        Effect::Clap { id: id.clone(), name: name.clone(), params: params.clone(), state: state.clone() }
                    }
                };
                Some(Slot {
                    effect,
                    bypassed: slot.bypassed,
                    input_gain: slot.input_gain,
                    output_gain: slot.output_gain,
                    wet: slot.wet,
                    window: None,
                    rack_zoom: None,
                    separate_process: slot.separate_process,
                })
            })
            .collect();
        Self { version: 1, name: name.into(), slots, rack: None }
    }

    /// Slots for a pair, with fresh IDs; each EQ gets its own copy of the settings (returned as
    /// new profiles, stored under the slot's ID).
    pub fn instantiate(&self) -> (Vec<EffectSlot>, Vec<EqProfile>) {
        let mut profiles = Vec::new();
        let slots = self
            .slots
            .iter()
            .take(crate::effects::MAX_SLOTS_PER_PAIR)
            .map(|saved| {
                let id = Uuid::new_v4();
                let kind = match &saved.effect {
                    Effect::Eq { profile } => {
                        let mut copy = profile.clone();
                        copy.id = id;
                        profiles.push(copy);
                        EffectKind::Eq { profile_id: id }
                    }
                    Effect::Jsfx { path, sliders } => EffectKind::Jsfx { path: path.clone(), sliders: sliders.clone() },
                    Effect::AudioUnit { component, state } => {
                        EffectKind::AudioUnit { component: component.clone(), state: state.clone() }
                    }
                    Effect::Lv2 { uri, name, controls } => {
                        EffectKind::Lv2 { uri: uri.clone(), name: name.clone(), controls: controls.clone() }
                    }
                    Effect::Clap { id, name, params, state } => {
                        EffectKind::Clap { id: id.clone(), name: name.clone(), params: params.clone(), state: state.clone() }
                    }
                };
                EffectSlot {
                    id,
                    kind,
                    bypassed: saved.bypassed,
                    input_gain: saved.input_gain,
                    output_gain: saved.output_gain,
                    wet: saved.wet,
                    separate_process: saved.separate_process,
                }
            })
            .collect();
        (slots, profiles)
    }

    /// How many effects in a chain file this version left out (unknown kinds).
    pub fn skipped_in(text: &str) -> usize {
        cson_edit::parse(text).map_or(0, |doc| json::undecodable::<Slot>(doc.root(), "slots"))
    }

    pub fn file_name(name: &str) -> String {
        let cleaned: String = name.trim().chars().map(|c| if "/:\\".contains(c) { '-' } else { c }).collect();
        format!("{}.{}", if cleaned.is_empty() { "Chain" } else { &cleaned }, FILE_EXTENSION)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_a_mac_chain_file_and_skips_unknown_effects() {
        let json = r#"{"name":"Vocal","version":1,"slots":[
            {"effect":{"eq":{"_0":{"id":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A10","name":"EQ","gains":[1,2,3,4,5,6,7,8,9,10],"qs":[1.41,1.41,1.41,1.41,1.41,1.41,1.41,1.41,1.41,1.41],"preamp":-3}}},"bypassed":false,"inputGain":0,"outputGain":1.5,"rackZoom":2},
            {"effect":{"jsfx":{"path":"/fx/comp","sliders":{"0":-12}}},"bypassed":true,"inputGain":0,"outputGain":0,"window":{"x":1}},
            {"effect":{"vst9":{"id":"x"}},"bypassed":false,"inputGain":0,"outputGain":0}
        ]}"#;
        let chain: ChainPreset = json::from_str(json).unwrap();
        assert_eq!(chain.slots.len(), 2);
        assert_eq!(ChainPreset::skipped_in(json), 1);
        let (slots, profiles) = chain.instantiate();
        assert_eq!(slots[0].eq_profile_id(), Some(slots[0].id));
        assert_eq!(profiles[0].id, slots[0].id);
        assert_eq!(profiles[0].preamp, -3.0);
        assert_eq!(slots[0].output_gain, 1.5);
        assert!(slots[1].bypassed);
        // The window state is written back unchanged.
        assert!(json::to_string(&chain).unwrap().contains(r#""window": {"#));
    }

    #[test]
    fn capture_round_trip() {
        let id = Uuid::new_v4();
        let mut profile = EqProfile::flat(id);
        profile.gains[0] = 6.0;
        let slot = EffectSlot::new_with_id(id, EffectKind::Eq { profile_id: id });
        let chain = ChainPreset::capture("x", &[slot], &[(id, profile.clone())].into());
        let back: ChainPreset = json::from_str(&json::to_string(&chain).unwrap()).unwrap();
        assert_eq!(back, chain);
        assert_eq!(ChainPreset::file_name("a/b"), "a-b.msfxchain");
    }
}
