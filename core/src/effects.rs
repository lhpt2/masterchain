//! Effects in a pair's chain. The JSON matches the macOS app's (Swift's synthesized
//! `Codable`), so chains and scenes move between both; kinds a version doesn't support stay in
//! place and pass audio through, unknown kinds are left out when reading.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use uuid::Uuid;

/// An Audio Unit (macOS only – kept so chains from a Mac load here).
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AuComponent {
    #[serde(rename = "type")]
    pub component_type: u32,
    pub subtype: u32,
    pub manufacturer: u32,
    pub name: String,
    pub manufacturer_name: String,
}

/// What an effect slot does.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum EffectKind {
    /// The built-in 10-band EQ with the settings stored under `profile_id`.
    Eq {
        #[serde(rename = "profileID")]
        profile_id: Uuid,
    },
    /// A JSFX plugin (macOS app; not hosted on Linux yet).
    Jsfx {
        path: String,
        #[serde(default)]
        sliders: BTreeMap<u32, f64>,
    },
    /// An Audio Unit (macOS only).
    AudioUnit {
        #[serde(rename = "_0")]
        component: AuComponent,
        #[serde(default, skip_serializing_if = "Option::is_none", with = "base64_opt")]
        state: Option<Vec<u8>>,
    },
    /// An LV2 plugin (Linux): its URI and control port values by symbol.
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

/// One effect in a pair's chain.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EffectSlot {
    pub id: Uuid,
    pub kind: EffectKind,
    #[serde(default)]
    pub bypassed: bool,
    /// Gain staging in dB before …
    #[serde(default)]
    pub input_gain: f64,
    /// … and after the effect.
    #[serde(default)]
    pub output_gain: f64,
    /// Dry/wet, 0 (dry) … 1 (wet); missing: wet.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wet: Option<f64>,
    /// Linux: the plugin runs in a process of its own (a crash only stops this effect).
    #[serde(default, skip_serializing_if = "is_false")]
    pub separate_process: bool,
    /// A JSFX's own saved data (`@serialize`), as base64: plugins like ReEQ keep their
    /// settings there.
    #[serde(default, skip_serializing_if = "Option::is_none", with = "crate::effects::base64_opt")]
    pub jsfx_data: Option<Vec<u8>>,
}

pub(crate) fn is_false(value: &bool) -> bool {
    !value
}

pub const GAIN_RANGE: (f64, f64) = (-24.0, 24.0);
pub const MAX_SLOTS_PER_PAIR: usize = 8;

impl EffectSlot {
    pub fn new_with_id(id: Uuid, kind: EffectKind) -> Self {
        Self { id, kind, bypassed: false, input_gain: 0.0, output_gain: 0.0, wet: None, separate_process: false, jsfx_data: None }
    }

    pub fn new(kind: EffectKind) -> Self {
        Self { id: Uuid::new_v4(), kind, bypassed: false, input_gain: 0.0, output_gain: 0.0, wet: None, separate_process: false, jsfx_data: None }
    }

    pub fn eq_profile_id(&self) -> Option<Uuid> {
        match self.kind {
            EffectKind::Eq { profile_id } => Some(profile_id),
            _ => None,
        }
    }
}

/// `Data?` as Swift encodes it: base64 text.
pub(crate) mod base64_opt {
    use base64::Engine;
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(value: &Option<Vec<u8>>, s: S) -> Result<S::Ok, S::Error> {
        match value {
            Some(bytes) => s.serialize_str(&base64::engine::general_purpose::STANDARD.encode(bytes)),
            None => s.serialize_none(),
        }
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Option<Vec<u8>>, D::Error> {
        let text: Option<String> = Option::deserialize(d)?;
        text.map(|t| base64::engine::general_purpose::STANDARD.decode(t).map_err(serde::de::Error::custom))
            .transpose()
    }
}

/// Bytes as base64 (empty: left out by the caller).
pub(crate) mod base64_vec {
    use base64::Engine;
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(value: &[u8], s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&base64::engine::general_purpose::STANDARD.encode(value))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Vec<u8>, D::Error> {
        let text = String::deserialize(d)?;
        base64::engine::general_purpose::STANDARD.decode(text).map_err(serde::de::Error::custom)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json::{self, deserialize_lossy};

    #[test]
    fn reads_slots_saved_by_the_mac_app() {
        let json = r#"[
            {"id":"0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0","kind":{"eq":{"profileID":"8C3E6A2A-1B0A-4C55-9C11-2E0F4B1D7A10"}},"bypassed":false,"inputGain":-2,"outputGain":0},
            {"id":"1F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0","kind":{"jsfx":{"path":"/fx/comp","sliders":{"0":-12,"2":4}}},"bypassed":true},
            {"id":"2F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0","kind":{"audioUnit":{"_0":{"type":1635083896,"subtype":1,"manufacturer":2,"name":"Reverb","manufacturerName":"Acme"},"state":"AAEC"}}},
            {"id":"3F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0","kind":{"vst9":{"path":"x"}}}
        ]"#;
        #[derive(Deserialize)]
        struct Wrap(#[serde(deserialize_with = "deserialize_lossy")] Vec<EffectSlot>);
        let slots = json::from_str::<Wrap>(json).unwrap().0;
        assert_eq!(slots.len(), 3); // the unknown kind is left out
        assert_eq!(slots[0].input_gain, -2.0);
        assert!(matches!(&slots[1].kind, EffectKind::Jsfx { sliders, .. } if sliders[&2] == 4.0));
        assert!(matches!(&slots[2].kind, EffectKind::AudioUnit { state: Some(s), .. } if s == &vec![0, 1, 2]));
        // Written back the same way.
        let again: EffectSlot = json::from_str(&json::to_string(&slots[2]).unwrap()).unwrap();
        assert_eq!(again, slots[2]);
    }

    #[test]
    fn lv2_round_trip() {
        let slot = EffectSlot::new(EffectKind::Lv2 { uri: "urn:x".into(), name: "X".into(), controls: [("gain".to_string(), 0.5)].into() });
        let text = json::to_string(&slot).unwrap();
        assert!(text.contains(r#""lv2": {"#) && text.contains(r#""uri": "urn:x""#), "{text}");
        assert_eq!(json::from_str::<EffectSlot>(&text).unwrap(), slot);
    }

    #[test]
    fn clap_round_trip() {
        let slot = EffectSlot::new(EffectKind::Clap { id: "org.x".into(), name: "X".into(), params: [(7, 0.25)].into(), state: Some(vec![1, 2, 255]) });
        let text = json::to_string(&slot).unwrap();
        assert!(text.contains(r#""clap": {"#) && text.contains(r#""state": "AQL/""#), "{text}");
        assert_eq!(json::from_str::<EffectSlot>(&text).unwrap(), slot);
    }
}
