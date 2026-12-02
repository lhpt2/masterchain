//! The same plugin in another format (Audio Unit ↔ CLAP): recognizing it, and carrying its
//! settings over – there is no standard for either, so this is best effort:
//! - The same plugin: same name and vendor, compared without case, spaces and punctuation (a CLAP
//!   ID like "com.tokyodawn.kotelnikov" counts as naming the vendor too).
//! - Its whole state: plugins made with JUCE keep the same bytes in both formats (the AU state's
//!   `jucePluginState` entry, a CLAP state as it is); other plugins' states don't carry over.
//! - Parameters (when the state doesn't): by name, as a share of each format's range.

use std::collections::BTreeMap;

/// The key JUCE's Audio Unit wrapper keeps the plugin's own state under.
pub const JUCE_STATE_KEY: &str = "jucePluginState";

/// A name or vendor reduced to letters and digits, lowercased ("TDR Kotelnikov" → "tdrkotelnikov").
pub fn normalized(text: &str) -> String {
    text.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect()
}

/// Whether two plugins are the same one: the same name, and the vendors agree (or one of them
/// isn't known, e.g. a CLAP effect that isn't installed – then its ID must name the vendor).
pub fn is_same_plugin(name: &str, vendor: &str, clap_name: &str, clap_vendor: Option<&str>, clap_id: &str) -> bool {
    let a = normalized(name);
    if a.is_empty() || (a != normalized(clap_name) && a != normalized(strip_vendor(clap_name, vendor))) {
        return false;
    }
    let v = normalized(vendor);
    if let Some(clap_vendor) = clap_vendor {
        let w = normalized(clap_vendor);
        if !w.is_empty() {
            return v.is_empty() || v == w || v.contains(&w) || w.contains(&v);
        }
    }
    let id = normalized(clap_id);
    v.is_empty() || id.contains(&v) || vendor_words(vendor).iter().any(|word| id.contains(word))
}

/// "Vendor Plugin" with vendor "Vendor" becomes " Plugin" (some formats put the vendor in the name).
fn strip_vendor<'a>(name: &'a str, vendor: &str) -> &'a str {
    let vendor = vendor.trim();
    if vendor.is_empty() || !name.to_lowercase().starts_with(&vendor.to_lowercase()) {
        return name;
    }
    name.char_indices().nth(vendor.chars().count()).map_or("", |(i, _)| &name[i..])
}

/// A vendor's words of 4 letters or more ("Tokyo Dawn Labs" → tokyo, dawn, labs).
fn vendor_words(vendor: &str) -> Vec<String> {
    vendor.split(|c: char| !c.is_alphanumeric()).map(normalized).filter(|w| w.chars().count() >= 4).collect()
}

/// The plugin's own state inside an Audio Unit's state (a property list) – for a CLAP effect of
/// the same plugin. None if it has none (not a JUCE plugin).
pub fn clap_state_from_audio_unit_state(data: &[u8]) -> Option<Vec<u8>> {
    let plist::Value::Dictionary(dict) = plist::Value::from_reader(std::io::Cursor::new(data)).ok()? else { return None };
    match dict.get(JUCE_STATE_KEY)? {
        plist::Value::Data(state) if !state.is_empty() => Some(state.clone()),
        _ => None,
    }
}

/// An Audio Unit state (a binary property list, as `AUAudioUnit.fullState` takes it) for this
/// component, holding a CLAP effect's state the way JUCE's AU wrapper reads it.
pub fn audio_unit_state_from_clap_state(state: &[u8], kind: u32, subtype: u32, manufacturer: u32, name: &str) -> Option<Vec<u8>> {
    if state.is_empty() {
        return None;
    }
    // The AU preset keys (version 0 and the component's codes – as signed 32-bit numbers – must
    // match, or the unit refuses the state), plus JUCE's own entry.
    let mut dict = plist::Dictionary::new();
    dict.insert("version".into(), plist::Value::Integer(0.into()));
    for (key, code) in [("type", kind), ("subtype", subtype), ("manufacturer", manufacturer)] {
        dict.insert(key.into(), plist::Value::Integer(i64::from(code as i32).into()));
    }
    dict.insert("name".into(), plist::Value::String(name.into()));
    dict.insert(JUCE_STATE_KEY.into(), plist::Value::Data(state.to_vec()));
    let mut out = Vec::new();
    plist::to_writer_binary(&mut out, &plist::Value::Dictionary(dict)).ok()?;
    Some(out)
}

/// A parameter for carrying values over by name.
#[derive(Clone, Debug, PartialEq)]
pub struct Parameter {
    pub name: String,
    pub min: f64,
    pub max: f64,
    pub value: f64,
}

impl Parameter {
    /// Its value as a share of its range (0 … 1).
    pub fn share(&self) -> f64 {
        if self.max > self.min { ((self.value - self.min) / (self.max - self.min)).clamp(0.0, 1.0) } else { 0.0 }
    }
}

/// The values for `target`'s parameters (by its index) from `source`'s of the same name: the same
/// share of each one's range. Parameters without a match are left out.
pub fn transfer(source: &[Parameter], target: &[Parameter]) -> BTreeMap<usize, f64> {
    let mut by_name: BTreeMap<String, &Parameter> = BTreeMap::new();
    for parameter in source {
        let key = normalized(&parameter.name);
        if !key.is_empty() {
            by_name.entry(key).or_insert(parameter);
        }
    }
    target
        .iter()
        .enumerate()
        .filter_map(|(index, parameter)| {
            let found = by_name.get(&normalized(&parameter.name))?;
            Some((index, parameter.min + found.share() * (parameter.max - parameter.min)))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_plugin() {
        assert!(is_same_plugin("TDR Kotelnikov", "Tokyo Dawn Labs", "TDR Kotelnikov", Some("Tokyo Dawn Labs"), "com.tokyodawn.kotelnikov"));
        // Not installed (no vendor known): the ID names it.
        assert!(is_same_plugin("TDR Kotelnikov", "Tokyo Dawn Labs", "TDR Kotelnikov", None, "com.tokyodawn.kotelnikov"));
        assert!(is_same_plugin("Surge XT Effects", "Surge Synth Team", "Surge XT Effects", Some("Surge Synth Team"), "org.surge-synth-team.surge-xt-fx"));
        assert!(!is_same_plugin("Compressor", "Vendor A", "Compressor", Some("Vendor B"), "b.compressor"));
        assert!(!is_same_plugin("Reverb", "X", "Delay", Some("X"), "x.delay"));
        // the vendor in the name
        assert!(is_same_plugin("Plugin", "Vendor", "Vendor Plugin", Some("Vendor"), "vendor.plugin"));
    }

    #[test]
    fn juce_state_both_ways() {
        let juce = vec![1u8, 2, 3, 250];
        let au = audio_unit_state_from_clap_state(&juce, 0x6175_6678, 1, 0xFFFF_FFFF, "X").unwrap();
        assert_eq!(clap_state_from_audio_unit_state(&au), Some(juce));
        let plist::Value::Dictionary(dict) = plist::Value::from_reader(std::io::Cursor::new(&au)).unwrap() else { panic!("dict") };
        assert_eq!(dict.get("version").and_then(plist::Value::as_signed_integer), Some(0));
        assert_eq!(dict.get("manufacturer").and_then(plist::Value::as_signed_integer), Some(-1));
        // Not a JUCE plugin's state: nothing to carry over.
        let mut other = plist::Dictionary::new();
        other.insert("version".into(), plist::Value::Integer(0.into()));
        other.insert("data".into(), plist::Value::Data(vec![9]));
        let mut bytes = Vec::new();
        plist::to_writer_binary(&mut bytes, &plist::Value::Dictionary(other)).unwrap();
        assert_eq!(clap_state_from_audio_unit_state(&bytes), None);
        assert_eq!(clap_state_from_audio_unit_state(b"nonsense"), None);
        assert_eq!(audio_unit_state_from_clap_state(&[], 1, 2, 3, "X"), None);
    }

    #[test]
    fn parameters_by_name_and_share() {
        let p = |name: &str, min, max, value| Parameter { name: name.into(), min, max, value };
        let source = [p("Threshold (dB)", -60.0, 0.0, -30.0), p("Mix", 0.0, 100.0, 25.0)];
        let target = [p("mix", 0.0, 1.0, 1.0), p("Threshold dB", 0.0, 1.0, 0.0), p("Other", 0.0, 1.0, 0.0)];
        assert_eq!(transfer(&source, &target), BTreeMap::from([(0, 0.25), (1, 0.5)]));
    }
}
