//! `masterchain lv2-ui <slot>`: shows an LV2 plugin window made with GTK (in a process of its
//! own, since GTK 2 and 3 can't share one with each other or with the other windows) and keeps
//! it in step with the plugin in the service.

use crate::control::Client;
use crate::service::Snapshot;
use masterchain_core::effects::EffectKind;
use masterchain_core::json;
use std::time::{Duration, Instant};

pub fn run(slot: &str) -> Result<(), String> {
    let mut client = Client::connect().map_err(|_| "MasterChain isn't running.".to_string())?;
    let snapshot: Snapshot = json::from_str(&client.request("snapshot")?).map_err(|e| e.to_string())?;
    let (pair, effect) = snapshot
        .state
        .chains
        .iter()
        .enumerate()
        .find_map(|(p, chain)| chain.iter().find(|s| s.id.to_string() == slot).map(|s| (p, s.clone())))
        .ok_or("No such effect.")?;
    let EffectKind::Lv2 { uri, name, .. } = &effect.kind else { return Err("Not an LV2 effect.".into()) };
    let channels = snapshot.state.routes.len();
    let title = format!("{name} – {}", masterchain_core::routing::pair_label(pair, channels));

    let world = masterchain_lv2::World::load();
    let mut window = world.open_toolkit_ui(uri, &title)?;
    let mut last_poll = Instant::now() - Duration::from_secs(1);
    while window.idle() {
        for (port, value) in window.take_changes() {
            if let Some(symbol) = window.symbol(port).map(str::to_string) {
                window.noted(port, value);
                client.request(&format!("lv2-set {slot} {symbol} {value}"))?;
            }
        }
        if last_poll.elapsed() >= Duration::from_millis(40) {
            last_poll = Instant::now();
            // Values set elsewhere, and the plugin's meters. An error: the effect or the
            // service is gone – close.
            let answer = client.request(&format!("lv2-values {slot}"))?;
            for item in answer.split_whitespace() {
                let Some((key, value)) = item.split_once('=') else { continue };
                let Ok(value) = value.parse::<f32>() else { continue };
                let port = match key.strip_prefix('#') {
                    Some(port) => port.parse().ok(),
                    None => window.port(key),
                };
                if let Some(port) = port {
                    window.set(port, value);
                }
            }
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    Ok(())
}
