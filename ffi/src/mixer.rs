//! What the input mixer does to the mixes (`masterchain_core::mixer`) for the app: one entry
//! point, `mc_mixer(operation, arguments)`, with JSON in and out.

use crate::{guarded, returned, text_of};
use masterchain_core::json::{self, Opaque};
use masterchain_core::mixer::{self, InputMix, MixSource};
use std::ffi::c_char;
use uuid::Uuid;

fn field<T: serde::de::DeserializeOwned>(args: &Opaque, key: &str) -> Option<T> {
    args.get(key)?.decode().ok()
}

fn to_json<T: serde::Serialize>(value: &T) -> Option<String> {
    json::to_string(value).ok()
}

fn run(operation: &str, args: &Opaque) -> Option<String> {
    let mixes: Vec<InputMix> = field(args, "mixes").unwrap_or_default();
    let multichannel: bool = field(args, "multichannel").unwrap_or(false);
    let facts = |mixes: &[InputMix]| to_json(&mixes.iter().map(|m| mixer::with_facts(m, multichannel)).collect::<Vec<_>>());
    match operation {
        "sources" => to_json(&mixer::engine_sources(&mixes)),
        "captures" => to_json(&mixer::captures(&mixes)),
        "capturedApps" => to_json(&mixer::captured_apps(&mixes)),
        "moving" => facts(&mixer::moving_source(&mixes, field(args, "source")?, field(args, "from")?, field(args, "to")?)),
        "ordered" => facts(&mixer::ordered(&mixes, &field::<Vec<Uuid>>(args, "ids")?)),
        "orderBy" => to_json(&mixer::order_moving_by(&mixes, field(args, "id")?, field(args, "step")?)),
        "orderBefore" => to_json(&mixer::order_moving_before(&mixes, field(args, "id")?, field::<Option<Uuid>>(args, "before").flatten())),
        "followingLinkedGain" => facts(&mixer::following_linked_gain(&mixes, &field::<MixSource>(args, "changed")?, field(args, "mix")?)),
        "linkedGain" => to_json(&mixer::linked_gain(&mixes, &field::<String>(args, "key")?, field(args, "except")?)),
        "removingMix" => to_json(&mixer::removing_mix(&field::<Vec<u8>>(args, "routes")?, field(args, "index")?)),
        "plan" => {
            // Kept for the levels alone (`mc_mixer_push_levels`).
            *PLANNED.lock().unwrap_or_else(|e| e.into_inner()) = Some((mixes.clone(), multichannel));
            to_json(&mixer::engine_plan(&mixes, multichannel))
        }
        "nestingOrder" => to_json(&mixer::nesting_order(&mixes)),
        "wouldNest" => to_json(&mixer::would_nest(&mixes, field(args, "mix")?, field(args, "target")?)),
        "facts" => to_json(&mixer::with_facts(&field::<InputMix>(args, "mix")?, multichannel)),
        "sourceFacts" => to_json(&mixer::source_with_facts(&field::<MixSource>(args, "source")?)),
        "edit" => {
            let mut mix: InputMix = field(args, "mix")?;
            let values: serde_json::Value = field(args, "args")?;
            mixer::edit(&mut mix, &field::<String>(args, "op")?, &values, multichannel)?;
            to_json(&mixer::with_facts(&mix, multichannel))
        }
        "editSource" => {
            let mut source: MixSource = field(args, "source")?;
            let values: serde_json::Value = field(args, "args")?;
            mixer::edit_source(&mut source, &field::<String>(args, "op")?, &values)?;
            to_json(&mixer::source_with_facts(&source))
        }
        // Per count of channels (0 … 16), per channel: its name, and its share when mixed down.
        "tables" => {
            let most = mixer::MAX_CHANNELS as usize;
            let names: Vec<Vec<String>> = (0..=most).map(|n| (0..most).map(|c| mixer::channel_name(c, n)).collect()).collect();
            let downmix: Vec<Vec<[f32; 2]>> = (0..=most).map(|n| (0..most).map(|c| { let (l, r) = mixer::downmix_gains(c, n); [l, r] }).collect()).collect();
            to_json(&serde_json::json!({ "names": names, "downmix": downmix }))
        }
        _ => None,
    }
}

/// The mixes of the last plan (and whether multichannel): a fader drag changes only their levels.
static PLANNED: std::sync::Mutex<Option<(Vec<InputMix>, bool)>> = std::sync::Mutex::new(None);

/// A fader drag: the mixes of the last plan (`mc_mixer("plan", …)`) with new levels (a flat
/// list, see `masterchain_core::mixer::take_levels`), their gains and balances straight to the
/// engine – no JSON. False if the levels don't fit those mixes (then the app pushes them whole).
///
/// # Safety
/// `engine` from `mc_engine_new` (or null); `levels` `count` numbers.
#[no_mangle]
pub unsafe extern "C" fn mc_mixer_push_levels(engine: *mut crate::engine::McEngine, levels: *const f64, count: usize) -> bool {
    guarded(false, || {
        if engine.is_null() || levels.is_null() {
            return false;
        }
        let levels = std::slice::from_raw_parts(levels, count);
        let mut planned = PLANNED.lock().unwrap_or_else(|e| e.into_inner());
        let Some((mixes, multichannel)) = planned.as_mut() else { return false };
        if mixer::take_levels(mixes, levels).is_none() {
            return false;
        }
        for mix in mixer::engine_plan(mixes, *multichannel).mixes {
            let entries: Vec<crate::engine::McMixSource> =
                mix.sources.iter().map(|s| crate::engine::McMixSource { source: s.source as u32, gain_left: s.left, gain_right: s.right }).collect();
            crate::engine::mc_engine_set_balance(engine, mix.index, mix.balance[0], mix.balance[1]);
            crate::engine::mc_engine_set_mix(engine, mix.index, true, mix.gain, entries.as_ptr(), entries.len());
        }
        true
    })
}

/// An operation on mixes (see `masterchain_core::mixer`): `"sources"`, `"captures"`,
/// `"capturedApps"`, `"moving"`, `"ordered"`, `"orderBy"`, `"orderBefore"`,
/// `"followingLinkedGain"`, `"linkedGain"`, `"removingMix"`, `"plan"` (all the engine takes),
/// `"nestingOrder"`, `"wouldNest"`, `"facts"`/`"sourceFacts"` (a mix or source with what the app
/// reads of it), `"edit"`/`"editSource"` (a change, by `op` and `args`), `"tables"`; the
/// arguments as a JSON object (`mixes`, `multichannel` and what the operation takes). Mixes and
/// sources come back with their `facts`. Returns JSON (free with `mc_string_free`), or NULL for an unknown operation or
/// arguments that don't fit.
///
/// # Safety
/// NUL-terminated strings.
#[no_mangle]
pub unsafe extern "C" fn mc_mixer(operation: *const c_char, arguments: *const c_char) -> *mut c_char {
    guarded(std::ptr::null_mut(), || {
        let (Some(operation), Some(arguments)) = (text_of(operation), text_of(arguments)) else { return std::ptr::null_mut() };
        let Ok(args) = json::from_str::<Opaque>(&arguments) else { return std::ptr::null_mut() };
        run(&operation, &args).map_or(std::ptr::null_mut(), returned)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::{CStr, CString};

    fn call(operation: &str, args: &str) -> Option<String> {
        let (o, a) = (CString::new(operation).unwrap(), CString::new(args).unwrap());
        let out = unsafe { mc_mixer(o.as_ptr(), a.as_ptr()) };
        (!out.is_null()).then(|| unsafe { CStr::from_ptr(out) }.to_str().unwrap().split_whitespace().collect::<String>())
    }

    const MIXES: &str = r#""mixes":[
        {"id":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F11","name":"A","sources":[{"id":"00000000-0000-0000-0000-000000000001","kind":{"app":{"bundleID":"x","name":"X"}}}]},
        {"id":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F22","name":"B","sources":[]}]"#;

    #[test]
    fn operations_on_mixes() {
        assert_eq!(call("captures", &format!("{{{MIXES}}}")).unwrap(), r#"["app:x"]"#);
        assert_eq!(call("capturedApps", &format!("{{{MIXES}}}")).unwrap(), r#"["x"]"#);
        let moved = call("moving", &format!(r#"{{{MIXES},"source":"00000000-0000-0000-0000-000000000001","from":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F11","to":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F22"}}"#)).unwrap();
        assert!(moved.find("\"app\"").unwrap() > moved.find("\"B\"").unwrap(), "{moved}");
        assert_eq!(call("orderBy", &format!(r#"{{{MIXES},"id":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F11","step":1}}"#)).unwrap().matches('-').count(), 8);
        assert_eq!(call("orderBefore", &format!(r#"{{{MIXES},"id":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F22","before":null}}"#)).unwrap().matches('"').count(), 4);
        assert_eq!(call("removingMix", r#"{"routes":[1,128,130],"index":0}"#).unwrap(), "[1,0,128]");
        assert!(call("nothing", "{}").is_none());
    }

    #[test]
    fn plan_edits_and_facts() {
        let wide = r#"{"id":"6B1D6D7E-3C1A-4D53-9B0F-0D2A1C9E5F33","name":"W","sources":[{"kind":{"app":{"bundleID":"mpv","name":"mpv"}},"channels":6,"playedChannels":6}]}"#;
        let plan = call("plan", &format!(r#"{{"mixes":[{wide}],"multichannel":true}}"#)).unwrap();
        assert!(plan.contains(r#""lanes":[[0,1,2]]"#), "{plan}");
        let edited = call("edit", &format!(r#"{{"mix":{wide},"op":"setOutputPairs","args":{{"pairs":[1]}},"multichannel":true}}"#)).unwrap();
        assert!(edited.contains(r#""outputs":[[2],[3]]"#) && edited.contains(r#""channels":6,"gain":1,"lanes":3"#), "{edited}");
        let source = call("editSource", r#"{"source":{"kind":{"input":{"channel":0}}},"op":"setStripGainDB","args":{"strip":1,"db":-6}}"#).unwrap();
        assert!(source.contains(r#""stripGains":[0,-6]"#), "{source}");
        assert!(call("edit", &format!(r#"{{"mix":{wide},"op":"nope","args":{{}}}}"#)).is_none());
        let engine = unsafe { crate::engine::mc_engine_new(4, None, std::ptr::null_mut()) };
        assert!(!engine.is_null());
        call("plan", &format!(r#"{{"mixes":[{wide}],"multichannel":true}}"#)).unwrap();
        let fits = [-6.0, 0.0, 0.0, 0.0, 1.0, -3.0, 0.0, 0.0, 0.0, 0.0, 0.0];
        assert!(unsafe { mc_mixer_push_levels(engine, fits.as_ptr(), fits.len()) });
        assert!(!unsafe { mc_mixer_push_levels(engine, fits.as_ptr(), 4) });
        unsafe { crate::engine::mc_engine_free(engine) };
        let tables = call("tables", "{}").unwrap();
        assert!(tables.contains(r#"["L","R","C","LFE","Ls","Rs","7""#));
    }
}
