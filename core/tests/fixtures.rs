//! The files in Tests/Fixtures, which the macOS app's tests read as well: what one side writes,
//! the other must read – scenes, chains and REAPER preset libraries.

use masterchain_core::chain::{ChainPreset, Effect};
use masterchain_core::json;
use masterchain_core::routing::ChannelSource;
use masterchain_core::reaper;
use masterchain_core::rpl;
use masterchain_core::scene::Scene;
use std::path::PathBuf;

fn fixture(name: &str) -> String {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../Tests/Fixtures").join(name);
    std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
}

fn check_chain(chain: &ChainPreset) {
    assert_eq!(chain.slots.len(), 3);
    match &chain.slots[0].effect {
        Effect::Eq { profile } => {
            assert_eq!(profile.name, "Warm");
            assert_eq!(profile.gains[0], 6.0);
            assert_eq!(profile.qs[9], 2.0);
            assert_eq!(profile.preamp, -3.0);
        }
        other => panic!("not an EQ: {other:?}"),
    }
    assert_eq!(chain.slots[0].input_gain, -2.0);
    match &chain.slots[1].effect {
        Effect::Jsfx { path, sliders } => {
            assert!(path.ends_with("loser/3BandEQ"));
            assert_eq!(sliders[&0], -12.0);
            assert_eq!(sliders[&2], 4.5);
        }
        other => panic!("not JSFX: {other:?}"),
    }
    assert!(chain.slots[1].bypassed);
    match &chain.slots[2].effect {
        Effect::AudioUnit { component, state } => {
            assert_eq!(component.name, "AUDelay");
            assert_eq!(component.component_type, 1635083896);
            assert_eq!(state.as_deref(), Some(&[1u8, 2, 3, 4][..]));
        }
        other => panic!("not an Audio Unit: {other:?}"),
    }
}

#[test]
fn scene() {
    let text = fixture("Live.mcscene");
    let scene: Scene = json::from_str(&text).unwrap();
    assert_eq!(scene.name, "Live");
    assert_eq!(scene.device_name, "Scarlett 4i4 USB");
    let routes: Vec<ChannelSource> = scene.routes.iter().map(|&r| ChannelSource::from_raw(r)).collect();
    assert_eq!(routes, [ChannelSource::Left, ChannelSource::Right, ChannelSource::Input(0), ChannelSource::Input(0)]);
    assert!(scene.volumes[1].muted && !scene.volumes[1].follows_volume_keys);
    assert_eq!(scene.chain_bypassed, [false, true]);
    assert_eq!(scene.auto_gain, [true, false]);
    assert!(scene.color_coding);
    assert_eq!(scene.pair_colors["1"], "#3366CC");
    check_chain(&scene.chains[0]);
    assert!(scene.chains[1].slots.is_empty());

    // Written back into the file: what this version doesn't know (capture device, windows,
    // display) stays, and the result reads the same.
    let written = json::update(&text, &scene).unwrap();
    for kept in ["capture", "BlackHole16ch_UID", "racks", "glassWindows", "showsGainStaging"] {
        assert!(written.contains(kept), "{kept} lost:\n{written}");
    }
    assert_eq!(json::from_str::<Scene>(&written).unwrap(), scene);
}

#[test]
fn current_scene() {
    // The macOS app's current setup: its newer blocks (where the outputs played, what it notes,
    // what it starts with) stay when this side writes the scene back.
    let text = fixture("Current.mcscene");
    let scene: Scene = json::from_str(&text).unwrap();
    assert_eq!(scene.name, "Current");
    assert_eq!(scene.outputs.len(), 2);
    assert_eq!((scene.outputs[1].device.as_str(), scene.outputs[1].channel), ("Scarlett 4i4 USB", 2));
    assert!(scene.launch.is_some() && scene.state.is_some());
    // the mixer, as the REAPER export reads it, with its extras ignored
    let mixer: masterchain_core::reaper::Mixer = scene.mixer.as_ref().unwrap().decode().unwrap();
    assert_eq!(mixer.mixes[0].sources[0].kind.key(), "app:com.apple.Music");
    assert_eq!(mixer.mixes[0].volume_db, -3.0);
    let written = json::update(&text, &scene).unwrap();
    for kept in ["launch", "Vocal.RfxChain", "strip_widths", "newApplicationsTo", "dockedMix", "invertedSources"] {
        assert!(written.contains(kept), "{kept} lost:\n{written}");
    }
    assert_eq!(json::from_str::<Scene>(&written).unwrap(), scene);
}

#[test]
fn chain() {
    // A REAPER FX chain as MasterChain writes it: all of the chain, REAPER reads it too.
    let text = fixture("Vocal.RfxChain");
    let (chain, skipped) = reaper::rfx_to_chain(&text, "Vocal");
    assert_eq!(skipped, 0);
    assert_eq!(chain.name, "Vocal");
    check_chain(&chain);
    assert!(chain.rack.is_some());
    // Written again, it reads the same.
    // (the EQ's settings get an ID of their own each time they are read)
    let mut again = reaper::rfx_to_chain(&reaper::chain_to_rfx(&chain), "Vocal").0;
    if let (Effect::Eq { profile: a }, Effect::Eq { profile: b }) = (&mut again.slots[0].effect, &chain.slots[0].effect) {
        a.id = b.id;
    }
    assert_eq!(again, chain);
}

#[test]
fn preset_library() {
    let bank = rpl::parse(&fixture("3BandEQ.rpl")).unwrap();
    assert_eq!(bank.name, "JS: loser/3BandEQ");
    assert_eq!(bank.presets.len(), 2);
    assert_eq!(bank.presets[0].name, "Gentle");
    assert_eq!(bank.presets[0].sliders.len(), 2);
    assert_eq!(bank.presets[0].sliders[&0], 3.0);
    assert_eq!(bank.presets[0].sliders[&2], 0.25);
    assert_eq!(bank.presets[1].name, "Hard knee");
    assert_eq!(bank.presets[1].sliders[&0], -6.0);
    assert_eq!(rpl::parse(&rpl::serialize(&bank)).unwrap(), bank);
}
