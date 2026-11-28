//! Reading and writing the files with `cson_edit`.
//!
//! MasterChain's files are CSON – scenes, settings, the current setup, learned MIDI controls –
//! on both systems (the macOS app's values cross as JSON and are written as CSON here). Reading
//! accepts JSON too (files of earlier versions). Exchange with REAPER uses REAPER's formats. `update` writes a value back into an existing file and keeps
//! its comments, layout and everything this version doesn't know.

use cson_edit::{KeyStyle, Node, ParseError, Quote, Separator, Style, Value};
use serde::de::{self, DeserializeOwned, Deserializer, MapAccess, SeqAccess, Visitor};
use serde::ser::{SerializeMap, SerializeSeq, Serializer};
use serde::{Deserialize, Serialize};
use std::fmt;

pub type Error = ParseError;

/// Style for files the macOS app must be able to read: standard JSON.
pub fn json_style() -> Style {
    Style {
        separator: Some(Separator::Colon),
        value_quote: Some(Quote::Double),
        key_style: Some(KeyStyle::Double),
        commas: Some(true),
        trailing_comma: Some(false),
        ..Style::default()
    }
}

pub fn from_str<T: DeserializeOwned>(text: &str) -> Result<T, Error> {
    cson_edit::from_str(text)
}

/// Style for MasterChain's own configuration files on Linux: CSON – bare keys, no commas,
/// no braces around the whole file.
pub fn cson_style() -> Style {
    Style {
        separator: Some(Separator::Colon),
        value_quote: Some(Quote::Double),
        key_style: Some(KeyStyle::Bare),
        commas: Some(false),
        trailing_comma: Some(false),
        ..Style::default()
    }
}

/// A value as a new CSON file (without braces around it: the fields at the top level).
pub fn to_cson<T: Serialize + ?Sized>(value: &T) -> Result<String, Error> {
    // An empty document has a brace-less root; the value's fields go into it.
    let mut doc = cson_edit::parse("")?;
    doc.merge_from(value)?;
    doc.set_style(cson_style());
    Ok(doc.to_cson_string())
}

/// A value as a new JSON file.
pub fn to_string<T: Serialize + ?Sized>(value: &T) -> Result<String, Error> {
    let mut doc = cson_edit::Document::from_serialize(value)?;
    doc.set_style(json_style());
    Ok(doc.to_cson_string())
}

/// A CSON file's text changed to hold the values of a JSON (or CSON) text: only what differs
/// changes, comments and layout stay, keys the values no longer have go. An original that
/// isn't CSON (none, JSON of an earlier version, broken): written anew.
pub fn cson_update_from_text(original: &str, text: &str) -> Result<String, Error> {
    let value: Opaque = from_str(text)?;
    cson_file(Some(original), &value)
}

/// A file's text for a value, as MasterChain writes its files: into the file as it is when it
/// is CSON (only what differs changes; comments, layout and what this version doesn't know
/// stay), else (none, JSON of an earlier version, broken) as a new CSON file.
pub fn cson_file<T: Serialize + ?Sized>(original: Option<&str>, value: &T) -> Result<String, Error> {
    match original {
        Some(o) if !o.trim().is_empty() && !o.trim_start().starts_with('{') && cson_edit::parse(o).is_ok() => update(o, value),
        _ => to_cson(value),
    }
}

/// A CSON (or JSON) file's text as JSON, for the macOS app's decoders.
pub fn json_from_text(text: &str) -> Result<String, Error> {
    let value: Opaque = from_str(text)?;
    to_string(&value)
}

/// Writes `value` into the file text `original`, changing only what differs. Falls back to a
/// new file if `original` doesn't parse.
pub fn update<T: Serialize + ?Sized>(original: &str, value: &T) -> Result<String, Error> {
    match cson_edit::parse(original) {
        Ok(mut doc) => {
            doc.merge_from(value)?;
            Ok(doc.to_cson_string())
        }
        Err(_) => to_string(value),
    }
}

/// How many elements of the array `key` in the object `node` don't decode as `T`.
pub fn undecodable<T: DeserializeOwned>(node: &Node<'_>, key: &str) -> usize {
    match node.value().get(key).map(Node::value) {
        Some(Value::Array { items, .. }) => items.iter().filter(|n| T::deserialize(*n).is_err()).count(),
        _ => 0,
    }
}

/// Elements of a JSON array of any kind, for `undecodable` over nested arrays.
pub fn array<'n, 'a>(node: &'n Node<'a>, key: &str) -> &'n [Node<'a>] {
    match node.value().get(key).map(Node::value) {
        Some(Value::Array { items, .. }) => items,
        _ => &[],
    }
}

/// Decodes the elements it can and leaves out the others (kinds this version doesn't know).
pub fn deserialize_lossy<'de, D, T>(deserializer: D) -> Result<Vec<T>, D::Error>
where
    D: Deserializer<'de>,
    T: DeserializeOwned,
{
    let values: Vec<Opaque> = Vec::deserialize(deserializer)?;
    Ok(values.iter().filter_map(|v| v.decode().ok()).collect())
}

/// Any JSON value, kept as is: settings that belong to the macOS app (window layout, display)
/// and elements decoded later.
#[derive(Clone, Debug, PartialEq, Default)]
pub enum Opaque {
    #[default]
    Null,
    Bool(bool),
    Int(i64),
    UInt(u64),
    Float(f64),
    Str(String),
    Array(Vec<Opaque>),
    Object(Vec<(String, Opaque)>),
}

impl Opaque {
    /// Decodes the value as `T`.
    pub fn decode<T: DeserializeOwned>(&self) -> Result<T, Error> {
        let node = Node::new(Value::from_serialize(self)?);
        T::deserialize(&node)
    }

    pub fn get(&self, key: &str) -> Option<&Opaque> {
        match self {
            Opaque::Object(entries) => entries.iter().find(|(k, _)| k == key).map(|(_, v)| v),
            _ => None,
        }
    }
}

impl Serialize for Opaque {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        match self {
            Opaque::Null => s.serialize_unit(),
            Opaque::Bool(b) => s.serialize_bool(*b),
            Opaque::Int(i) => s.serialize_i64(*i),
            Opaque::UInt(u) => s.serialize_u64(*u),
            Opaque::Float(f) => s.serialize_f64(*f),
            Opaque::Str(t) => s.serialize_str(t),
            Opaque::Array(items) => {
                let mut seq = s.serialize_seq(Some(items.len()))?;
                for item in items {
                    seq.serialize_element(item)?;
                }
                seq.end()
            }
            Opaque::Object(entries) => {
                let mut map = s.serialize_map(Some(entries.len()))?;
                for (k, v) in entries {
                    map.serialize_entry(k, v)?;
                }
                map.end()
            }
        }
    }
}

impl<'de> Deserialize<'de> for Opaque {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        struct V;
        impl<'de> Visitor<'de> for V {
            type Value = Opaque;
            fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
                f.write_str("any JSON value")
            }
            fn visit_unit<E>(self) -> Result<Opaque, E> {
                Ok(Opaque::Null)
            }
            fn visit_none<E>(self) -> Result<Opaque, E> {
                Ok(Opaque::Null)
            }
            fn visit_some<D: Deserializer<'de>>(self, d: D) -> Result<Opaque, D::Error> {
                Opaque::deserialize(d)
            }
            fn visit_bool<E>(self, b: bool) -> Result<Opaque, E> {
                Ok(Opaque::Bool(b))
            }
            fn visit_i64<E>(self, i: i64) -> Result<Opaque, E> {
                Ok(Opaque::Int(i))
            }
            fn visit_u64<E>(self, u: u64) -> Result<Opaque, E> {
                Ok(i64::try_from(u).map_or(Opaque::UInt(u), Opaque::Int))
            }
            fn visit_f64<E>(self, f: f64) -> Result<Opaque, E> {
                Ok(Opaque::Float(f))
            }
            fn visit_str<E: de::Error>(self, t: &str) -> Result<Opaque, E> {
                Ok(Opaque::Str(t.to_owned()))
            }
            fn visit_string<E>(self, t: String) -> Result<Opaque, E> {
                Ok(Opaque::Str(t))
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Opaque, A::Error> {
                let mut items = Vec::new();
                while let Some(item) = seq.next_element()? {
                    items.push(item);
                }
                Ok(Opaque::Array(items))
            }
            fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Opaque, A::Error> {
                let mut entries = Vec::new();
                while let Some(entry) = map.next_entry()? {
                    entries.push(entry);
                }
                Ok(Opaque::Object(entries))
            }
        }
        d.deserialize_any(V)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn odd_keys_survive_cson() {
        let json = r##"{"pairVolumesByDevice": {"AppleUSBAudioEngine:Focusrite:Scarlett 4i4 USB:1:1,2": [1], "a.b c": {"x": "#no comment"}}, "": 1, "k\"q": true}"##;
        let cson = cson_update_from_text("", json).unwrap();
        let back: Opaque = from_str(&cson).unwrap();
        let want: Opaque = from_str(json).unwrap();
        assert_eq!(back, want, "{cson}");
    }

    #[test]
    fn cson_files_keep_their_comments() {
        let original = "# my scene\nname: \"Live\"\nmixer: {\n  x: 1\n}\n";
        let text = cson_update_from_text(original, "{\"name\": \"Stage\", \"routes\": [1]}").unwrap();
        assert!(text.contains("# my scene"), "{text}");
        assert!(text.contains("name: \"Stage\"") && text.contains("routes:"), "{text}");
        assert!(!text.contains("mixer"), "{text}");
        // JSON of an earlier version: written anew as CSON
        assert!(cson_update_from_text("{\"name\": \"x\"}", "{\"name\": \"y\"}").unwrap().starts_with("name: \"y\""));
    }

    #[test]
    fn writes_plain_json() {
        let value: Opaque = from_str(r#"{"a":[1,2.5,"x",null,true],"b":{"c":-3}}"#).unwrap();
        let text = to_string(&value).unwrap();
        assert!(text.contains(r#""a": ["#) && text.contains(r#""c": -3"#), "{text}");
        assert_eq!(from_str::<Opaque>(&text).unwrap(), value);
    }

    #[test]
    fn cson_files_and_their_formatting() {
        #[derive(Serialize, Deserialize, PartialEq, Debug)]
        struct Config {
            name: String,
            level: f64,
            list: Vec<u32>,
        }
        let text = to_cson(&Config { name: "Live".into(), level: 0.5, list: vec![1, 2] }).unwrap();
        assert!(!text.trim_start().starts_with('{') && text.contains("name: \"Live\"") && !text.contains(','), "{text}");
        assert_eq!(from_str::<Config>(&text).unwrap(), Config { name: "Live".into(), level: 0.5, list: vec![1, 2] });
        // Edited by hand (comment, own layout): an update changes only the value.
        let hand = "# my setup\nname: 'Live'   # the scene\nlevel: 0.50\nlist: [1, 2]\n";
        let updated = update(hand, &Config { name: "Live".into(), level: 0.75, list: vec![1, 2] }).unwrap();
        assert!(updated.contains("# my setup") && updated.contains("# the scene") && updated.contains("0.75"), "{updated}");
    }

    #[test]
    fn update_keeps_comments_and_unknown_keys() {
        #[derive(Serialize, Deserialize)]
        struct S {
            name: String,
        }
        let text = update("# mine\n{\"name\": \"a\"}\n", &S { name: "b".into() }).unwrap();
        assert!(text.contains("# mine") && text.contains("\"b\""), "{text}");
    }
}
