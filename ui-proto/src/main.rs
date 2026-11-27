//! MasterChain's interface rebuilt in egui after docs/ui-spec, on a simulated model: to try
//! the interface on Linux (no audio). Run: `cargo run -p masterchain-ui-proto`.

mod app;
mod effects;
mod menu;
mod mixer;
mod model;
mod other;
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
        install_fonts(&cc.egui_ctx);
        Ok(Box::new(app::App::new()))
    }))
}

/// Inter first (as the Linux app); symbols come from the system's fonts (`system_fonts`).
fn install_fonts(ctx: &eframe::egui::Context) {
    use eframe::egui;
    let mut fonts = egui::FontDefinitions::default();
    fonts.font_data.insert("Inter".into(), std::sync::Arc::new(egui::FontData::from_static(include_bytes!("../../resources/fonts/Inter-Regular.otf"))));
    if let Some(family) = fonts.families.get_mut(&egui::FontFamily::Proportional) {
        family.insert(0, "Inter".into());
    }
    ctx.set_fonts(fonts);
}
