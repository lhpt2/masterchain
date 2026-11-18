//! MasterChain for Linux: routes the system's stereo output to several outputs of an audio
//! interface, each pair with its own effect chain. Runs as a JACK client on PipeWire and adds
//! a virtual default output ("MasterChain Input") that all applications play to.

mod engine;
mod model;
mod pipewire;
mod ui;

fn main() -> eframe::Result {
    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default().with_title("MasterChain").with_inner_size([760.0, 520.0]),
        ..Default::default()
    };
    eframe::run_native("MasterChain", options, Box::new(|_| Ok(Box::new(ui::App::new()))))
}
