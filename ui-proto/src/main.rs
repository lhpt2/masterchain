//! MasterChain's interface rebuilt in egui after docs/ui-spec, on a simulated model: to try
//! the interface on Linux (no audio). Run: `cargo run -p masterchain-ui-proto`.

mod app;
mod effects;
mod menu;
mod mixer;
mod model;
mod other;
mod theme;
mod widgets;

fn main() -> eframe::Result {
    let options = eframe::NativeOptions {
        viewport: eframe::egui::ViewportBuilder::default()
            .with_title("MasterChain (UI prototype)")
            .with_app_id("masterchain-ui-proto")
            .with_inner_size([470.0, 820.0]),
        renderer: eframe::Renderer::Glow,
        ..Default::default()
    };
    eframe::run_native("MasterChain UI prototype", options, Box::new(|cc| {
        theme::install(&cc.egui_ctx);
        Ok(Box::new(app::App::new()))
    }))
}
