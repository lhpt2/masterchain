//! MasterChain for Linux: routes the system's stereo output to several outputs of an audio
//! interface, each pair with its own effect chain. A background service (`masterchain daemon`)
//! runs the engine as a JACK client on PipeWire and adds a virtual default output ("MasterChain
//! Input"); windows and commands talk to it and can come and go.

mod backup;
mod combination;
mod control;
mod url;
mod bridge;
mod engine;
mod look;
mod lv2_helper;
mod model;
mod pipewire;
mod rules;
mod service;
mod theme;
mod ui;

use control::Client;
use ui::View;

const HELP: &str = "\
MasterChain – several outputs, one effect chain each

  masterchain                    open the main window (starts the background service)
  masterchain daemon             run the background service without windows
  masterchain rack <output>      open the rack of an output, e.g. masterchain rack 3/4
  masterchain browser            browse JSFX, LV2 effects and FX chains
  masterchain rules-window       rules: which applications play on which output
  masterchain mixer              the input mixer: applications and inputs in mixes
  masterchain settings           the settings window
  masterchain mix add [<name>] | remove <n> | source <n> app <id> | input <ch> | pair <ch> | volume <n> <dB> | mute <n> on|off | output <n> <output>…
  masterchain fx <output> [<n>]  open the FX window of an output (with its n-th effect)
  masterchain scene <name>       load a scene         masterchain save-scene <name>
  masterchain chain <output> <name>                   masterchain save-chain <output> <name>
  masterchain delete-chain <name>                     masterchain list plugins
  masterchain add <output> eq | <JSFX> | lv2:<URI>    masterchain remove <output> <n>
  masterchain bypass <output> [on|off]   masterchain separate <output> <n> on|off   masterchain restart <slot>
  masterchain add-output [<channel> <device>]       masterchain remove-output <output>
  masterchain output <output> system | <channel> <device>   (channel from 0: 0 → 1/2, 2 → 3/4)
  masterchain default-outputs   (outputs set up anew from the defaults)
  masterchain output-defaults all | main-only | main system | main <channel> <device>
  masterchain default on|off
  masterchain appearance glass | classic | transparent on|off | opacity <0.15…1>
  masterchain start | stop | status | quit
  masterchain list scenes | chains | devices | outputs | jsfx
  masterchain remote osc on|off | port <n> | feedback [<host>] <port> | pattern [<file>]
  masterchain masterchain://scene?name=Live   (URLs as on the Mac; resources/masterchain.desktop)";

fn window(root: View, client: Client, select: Option<uuid::Uuid>) -> Result<(), String> {
    let size = match root {
        View::Main => [480.0, 820.0],
        View::Rack(_) => [900.0, 330.0],
        View::Chain(_) => [960.0, 640.0],
        View::Browser => [860.0, 520.0],
        View::Rules => [820.0, 560.0],
        View::Mixer => [1000.0, 720.0],
        View::MixChain(_) | View::Effects => [960.0, 680.0],
        View::Settings => [780.0, 560.0],
    };
    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default().with_title("MasterChain").with_app_id("masterchain").with_inner_size(size).with_transparent(true),
        // Several windows render in one frame; with vsync each would wait for its own refresh.
        renderer: eframe::Renderer::Glow,
        glow_options: eframe::egui_glow::GlowConfiguration { vsync: false, ..Default::default() },
        ..Default::default()
    };
    eframe::run_native("MasterChain", options, Box::new(move |cc| {
            theme::install_fonts(&cc.egui_ctx);
            Ok(Box::new(ui::App::new(client, root, select)))
        })).map_err(|e| e.to_string())
}

fn run(args: &[String]) -> Result<(), String> {
    let words: Vec<&str> = args.iter().map(String::as_str).collect();
    match words.as_slice() {
        [] | ["show"] => window(View::Main, Client::connect_or_start()?, None),
        ["daemon"] | ["--headless"] => service::run(),
        [url] if url.starts_with("masterchain:") => {
            let words = url::words(url)?;
            if words.first().map(String::as_str) == Some("toggle") {
                let running = Client::connect().ok().and_then(|mut c| c.request("status").ok()).is_some_and(|s| s.starts_with("running"));
                return run(&[if running { "stop" } else { "start" }.to_string()]);
            }
            run(&words)
        }
        ["-h" | "--help" | "help"] => {
            println!("{HELP}");
            Ok(())
        }
        ["rack", output] => {
            let mut client = Client::connect_or_start()?;
            let pair = client.request(&format!("check-pair {output}"))?.trim().parse().map_err(|_| "?")?;
            window(View::Rack(pair), client, None)
        }
        ["fx", output, n] => {
            let mut client = Client::connect_or_start()?;
            let pair: usize = client.request(&format!("check-pair {output}"))?.trim().parse().map_err(|_| "?")?;
            let snapshot: service::Snapshot = masterchain_core::json::from_str(&client.request("snapshot")?).map_err(|e| e.to_string())?;
            let index = n.parse::<usize>().ok().filter(|&i| i >= 1).ok_or("Effects are counted from 1.")?;
            let slot = snapshot.state.chains.get(pair).and_then(|c| c.get(index - 1)).ok_or(format!("Output {output} has no effect {index}."))?;
            window(View::Chain(pair), client, Some(slot.id))
        }
        ["fx", output] => {
            let mut client = Client::connect_or_start()?;
            let pair: usize = client.request(&format!("check-pair {output}"))?.trim().parse().map_err(|_| "?")?;
            window(View::Chain(pair), client, None)
        }
        ["lv2-ui", slot] => lv2_helper::run(slot),
        ["plugin-host", socket, shm, rate, block] => {
            bridge::host(socket, shm, rate.parse().map_err(|_| "rate")?, block.parse().map_err(|_| "block")?)
        }
        ["browser"] => window(View::Browser, Client::connect_or_start()?, None),
        ["rules-window"] => window(View::Rules, Client::connect_or_start()?, None),
        ["mixer"] => window(View::Mixer, Client::connect_or_start()?, None),
        ["settings"] => window(View::Settings, Client::connect_or_start()?, None),
        ["quit"] => match Client::connect() {
            Ok(mut client) => client.request("quit").map(|_| ()),
            Err(_) => Ok(()), // not running
        },
        ["status"] => {
            match Client::connect() {
                Ok(mut client) => println!("{}", client.request("status")?),
                Err(_) => println!("not running"),
            }
            Ok(())
        }
        _ => {
            let answer = Client::connect_or_start()?.request(&words.join(" "))?;
            if !answer.is_empty() {
                println!("{answer}");
            }
            Ok(())
        }
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if let Err(message) = run(&args) {
        eprintln!("masterchain: {message}");
        std::process::exit(1);
    }
}
