//! Appearance: a "glass" look after macOS' Liquid Glass (translucent material, light edges,
//! capsule controls, soft depth) or egui's classic look; optionally transparent windows, through
//! which the desktop shows (needs a compositor; blur behind the window is up to it).

use eframe::egui::{self, Color32, CornerRadius, Margin, Shadow, Stroke, Theme, Vec2};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Appearance {
    pub glass: bool,
    pub transparent: bool,
    /// Opacity of the window background in transparent mode.
    pub opacity: f32,
}

impl Default for Appearance {
    fn default() -> Self {
        Self { glass: true, transparent: true, opacity: 0.85 }
    }
}

/// The system accent of macOS (blue).
const ACCENT: Color32 = Color32::from_rgb(10, 132, 255);

impl Appearance {
    fn background_alpha(&self) -> u8 {
        if self.transparent {
            (self.opacity.clamp(0.15, 1.0) * 255.0) as u8
        } else {
            255
        }
    }

    /// Sets the look for both the dark and the light theme (egui follows the system's).
    pub fn apply(&self, ctx: &egui::Context) {
        for theme in [Theme::Dark, Theme::Light] {
            let appearance = *self;
            ctx.style_mut_of(theme, |style| {
                *style = egui::Style { visuals: theme.default_visuals(), ..Default::default() };
                if appearance.glass {
                    appearance.glass_style(style, theme == Theme::Dark);
                } else {
                    let a = appearance.background_alpha();
                    let v = &mut style.visuals;
                    v.panel_fill = with_alpha(v.panel_fill, a);
                    v.window_fill = with_alpha(v.window_fill, a.max(230));
                }
            });
        }
    }

    fn glass_style(&self, style: &mut egui::Style, dark: bool) {
        let a = self.background_alpha();
        // Translucent "material" with light edges; controls as tinted glass.
        let (base, text, tint, edge) = if dark {
            (Color32::from_rgb(28, 30, 36), Color32::from_rgb(236, 238, 242), Color32::WHITE, Color32::from_white_alpha(46))
        } else {
            (Color32::from_rgb(242, 244, 248), Color32::from_rgb(28, 28, 32), Color32::BLACK, Color32::from_white_alpha(200))
        };
        let glass = |alpha: u8| with_alpha(tint, alpha);
        let v = &mut style.visuals;
        v.dark_mode = dark;
        v.panel_fill = with_alpha(base, a);
        v.window_fill = with_alpha(base, a.max(225));
        v.window_stroke = Stroke::new(1.0, edge);
        v.window_corner_radius = CornerRadius::same(18);
        v.menu_corner_radius = CornerRadius::same(14);
        v.window_shadow = Shadow { offset: [0, 10], blur: 32, spread: 0, color: Color32::from_black_alpha(if dark { 110 } else { 45 }) };
        v.popup_shadow = Shadow { offset: [0, 6], blur: 20, spread: 0, color: Color32::from_black_alpha(if dark { 90 } else { 35 }) };
        v.extreme_bg_color = glass(if dark { 22 } else { 14 });
        v.faint_bg_color = glass(if dark { 8 } else { 6 });
        v.code_bg_color = glass(16);
        v.selection.bg_fill = with_alpha(ACCENT, 170);
        v.selection.stroke = Stroke::new(1.5, Color32::WHITE); // text on the accent fill
        v.hyperlink_color = ACCENT;
        v.slider_trailing_fill = true;
        v.handle_shape = egui::style::HandleShape::Circle;
        v.striped = true;

        let capsule = CornerRadius::same(12);
        let w = &mut v.widgets;
        w.noninteractive.bg_fill = glass(if dark { 10 } else { 8 });
        w.noninteractive.weak_bg_fill = glass(if dark { 10 } else { 8 });
        w.noninteractive.bg_stroke = Stroke::new(1.0, edge);
        w.noninteractive.fg_stroke = Stroke::new(1.0, text);
        w.noninteractive.corner_radius = CornerRadius::same(14);
        for (state, fill, stroke) in [
            (&mut w.inactive, if dark { 26 } else { 16 }, edge),
            (&mut w.hovered, if dark { 44 } else { 28 }, with_alpha(edge, 120)),
            (&mut w.active, if dark { 64 } else { 40 }, with_alpha(ACCENT, 200)),
            (&mut w.open, if dark { 40 } else { 24 }, edge),
        ] {
            state.bg_fill = glass(fill);
            state.weak_bg_fill = glass(fill);
            state.bg_stroke = Stroke::new(1.0, stroke);
            state.fg_stroke = Stroke::new(1.0, text);
            state.corner_radius = capsule;
            state.expansion = 0.0;
        }
        w.hovered.expansion = 1.0;

        let s = &mut style.spacing;
        s.item_spacing = Vec2::new(8.0, 7.0);
        s.button_padding = Vec2::new(11.0, 4.0);
        s.interact_size.y = 24.0;
        s.window_margin = Margin::same(14);
        s.menu_margin = Margin::same(8);
        s.slider_rail_height = 5.0;
        s.combo_width = 90.0;
    }

    /// The window's clear color: transparent, so the panels decide what shows through.
    pub fn clear_color() -> [f32; 4] {
        [0.0; 4]
    }
}

fn with_alpha(color: Color32, alpha: u8) -> Color32 {
    let [r, g, b, _] = color.to_srgba_unmultiplied();
    Color32::from_rgba_unmultiplied(r, g, b, alpha)
}

/// A soft light from the top over the panel (glass highlight), drawn behind the content.
pub fn backdrop(ui: &egui::Ui, appearance: &Appearance) {
    if !appearance.glass {
        return;
    }
    let rect = ui.max_rect().expand(16.0);
    let dark = ui.visuals().dark_mode;
    let top = Color32::from_white_alpha(if dark { 18 } else { 70 });
    let tint = with_alpha(ACCENT, if dark { 10 } else { 8 });
    let mut mesh = egui::Mesh::default();
    let i = mesh.vertices.len() as u32;
    mesh.colored_vertex(rect.left_top(), top);
    mesh.colored_vertex(rect.right_top(), tint);
    mesh.colored_vertex(rect.left_bottom(), Color32::TRANSPARENT);
    mesh.colored_vertex(rect.right_bottom(), Color32::TRANSPARENT);
    mesh.add_triangle(i, i + 1, i + 2);
    mesh.add_triangle(i + 1, i + 3, i + 2);
    ui.painter().add(mesh);
}

/// A glass card for an effect or slot.
pub fn card(ui: &egui::Ui) -> egui::Frame {
    let v = ui.visuals();
    egui::Frame::new()
        .fill(v.widgets.noninteractive.bg_fill)
        .stroke(v.widgets.noninteractive.bg_stroke)
        .corner_radius(v.widgets.noninteractive.corner_radius)
        .inner_margin(Margin::symmetric(10, 8))
}

/// The interface font: Inter (SIL Open Font License, see resources/fonts/OFL.txt) – close to
/// the system font of macOS. egui's own fonts stay behind it for symbols and emoji.
pub fn install_fonts(ctx: &egui::Context) {
    let mut fonts = egui::FontDefinitions::default();
    fonts.font_data.insert(
        "Inter".into(),
        std::sync::Arc::new(egui::FontData::from_static(include_bytes!("../../resources/fonts/Inter-Regular.otf"))),
    );
    if let Some(family) = fonts.families.get_mut(&egui::FontFamily::Proportional) {
        family.insert(0, "Inter".into());
    }
    ctx.set_fonts(fonts);
}
