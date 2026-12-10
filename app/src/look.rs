//! The look after the Mac app: Geist (text), Phosphor (icons), a transparent window (the
//! desktop shows through a dark tint) with translucent "glass" panels –
//! tinted, with a light edge and a soft shadow.

#![allow(dead_code)] // shared with ui-proto; not every part is used here yet
use eframe::egui::{self, Color32, CornerRadius, FontData, FontDefinitions, FontFamily, FontId, Pos2, Rect, Shape, Stroke, StrokeKind, TextStyle, Vec2};
use std::sync::Arc;

/// Icons (Phosphor, regular), usable in any text – the code points the interface uses.
#[allow(dead_code)]
pub mod icon {
    pub const POWER: &str = "\u{e3da}";
    pub const SPEAKER: &str = "\u{e44a}";
    pub const SPEAKER_OFF: &str = "\u{e45a}";
    pub const GRID: &str = "\u{e296}";
    pub const LINK: &str = "\u{e2e2}";
    pub const LINK_BREAK: &str = "\u{e2e4}";
    pub const KEYBOARD: &str = "\u{e2d8}";
    pub const TRAY: &str = "\u{e010}";
    pub const DESKTOP: &str = "\u{e560}";
    pub const PIN: &str = "\u{e3e2}";
    pub const SLIDERS: &str = "\u{e432}";
    pub const SLIDERS_H: &str = "\u{e434}";
    pub const FADERS: &str = "\u{e228}";
    pub const MIC: &str = "\u{e326}";
    pub const APP: &str = "\u{e5da}";
    pub const LIST: &str = "\u{e2f0}";
    pub const BULLETS: &str = "\u{e2f2}";
    pub const DOTS: &str = "\u{e1fe}";
    pub const PLUS: &str = "\u{e3d4}";
    pub const PLUS_CIRCLE: &str = "\u{e3d6}";
    pub const MINUS: &str = "\u{e32a}";
    pub const CARET_UP: &str = "\u{e13c}";
    pub const CARET_DOWN: &str = "\u{e136}";
    pub const CARET_RIGHT: &str = "\u{e13a}";
    pub const SWAP: &str = "\u{e0a0}";
    pub const FOLDER: &str = "\u{e24a}";
    pub const RELOAD: &str = "\u{e036}";
    pub const EYE: &str = "\u{e220}";
    pub const EYE_OFF: &str = "\u{e224}";
    pub const TRASH: &str = "\u{e4a6}";
    pub const PROHIBIT: &str = "\u{e3de}";
    pub const X: &str = "\u{e4f6}";
    pub const INFO: &str = "\u{e2ce}";
    pub const GRAPH: &str = "\u{eb58}";
    pub const COLUMNS: &str = "\u{e546}";
    pub const ROWS: &str = "\u{e5a2}";
    pub const STACK: &str = "\u{e466}";
    pub const GEAR: &str = "\u{e270}";
    pub const WAVEFORM: &str = "\u{e802}";
    pub const STAR: &str = "\u{e46a}";
    pub const SEARCH: &str = "\u{e30c}";
    pub const PAUSE: &str = "\u{e39e}";
    pub const WARNING: &str = "\u{e4e0}";
    pub const HOURGLASS: &str = "\u{e2b2}";
    pub const SPEAKER_HIFI: &str = "\u{ea08}";
    pub const WINDOW: &str = "\u{e0f4}";
    pub const SINGLE: &str = "\u{e0f8}";
    pub const CHECK: &str = "\u{e182}";
    pub const COMPACT: &str = "\u{e482}";
    pub const SQUARES: &str = "\u{e464}";
}

pub fn install_fonts(ctx: &egui::Context) {
    let mut fonts = FontDefinitions::default();
    let add = |fonts: &mut FontDefinitions, name: &str, bytes: &'static [u8]| {
        fonts.font_data.insert(name.into(), Arc::new(FontData::from_static(bytes)));
    };
    add(&mut fonts, "Geist", include_bytes!("../../resources/fonts/Geist-Regular.ttf"));
    add(&mut fonts, "Geist Medium", include_bytes!("../../resources/fonts/Geist-Medium.ttf"));
    add(&mut fonts, "Geist SemiBold", include_bytes!("../../resources/fonts/Geist-SemiBold.ttf"));
    add(&mut fonts, "Phosphor", include_bytes!("../../resources/fonts/Phosphor.ttf"));
    add(&mut fonts, "Phosphor Fill", include_bytes!("../../resources/fonts/Phosphor-Fill.ttf"));
    let proportional = fonts.families.entry(FontFamily::Proportional).or_default();
    proportional.insert(0, "Geist".into());
    proportional.insert(1, "Phosphor".into());
    for (family, font) in [("medium", "Geist Medium"), ("semibold", "Geist SemiBold"), ("fill", "Phosphor Fill")] {
        fonts.families.insert(FontFamily::Name(family.into()), vec![font.into(), "Phosphor".into(), "Geist".into()]);
    }
    ctx.set_fonts(fonts);
    ctx.global_style_mut(style);
}

/// Text styles, spacing and the dark glass colors.
pub fn style(style: &mut egui::Style) {
    {
        style.text_styles = [
            (TextStyle::Heading, FontId::new(19.0, FontFamily::Name("semibold".into()))),
            (TextStyle::Body, FontId::new(13.5, FontFamily::Proportional)),
            (TextStyle::Button, FontId::new(13.5, FontFamily::Proportional)),
            (TextStyle::Small, FontId::new(11.0, FontFamily::Proportional)),
            (TextStyle::Monospace, FontId::new(12.5, FontFamily::Monospace)),
        ]
        .into();
        style.spacing.button_padding = Vec2::new(8.0, 3.0);
        style.spacing.item_spacing = Vec2::new(7.0, 6.0);
        let v = &mut style.visuals;
        *v = egui::Visuals::dark();
        v.panel_fill = Color32::TRANSPARENT;
        v.window_fill = Color32::from_rgba_unmultiplied(28, 32, 44, 225);
        v.window_stroke = Stroke::new(1.0, Color32::from_white_alpha(60));
        v.window_corner_radius = CornerRadius::same(14);
        v.menu_corner_radius = CornerRadius::same(10);
        v.extreme_bg_color = Color32::from_rgba_unmultiplied(0, 0, 0, 90);
        v.faint_bg_color = Color32::from_white_alpha(10);
        v.override_text_color = Some(Color32::from_rgb(240, 244, 250));
        v.selection.bg_fill = Color32::from_rgb(64, 156, 255);
        v.selection.stroke = Stroke::new(1.0, Color32::WHITE);
        v.hyperlink_color = Color32::from_rgb(140, 200, 255);
        let glassy = |w: &mut egui::style::WidgetVisuals, alpha: u8| {
            w.bg_fill = Color32::from_white_alpha(alpha);
            w.weak_bg_fill = Color32::from_white_alpha(alpha);
            w.bg_stroke = Stroke::new(1.0, Color32::from_white_alpha(alpha.saturating_add(14)));
            w.corner_radius = CornerRadius::same(8);
        };
        glassy(&mut v.widgets.inactive, 22);
        glassy(&mut v.widgets.hovered, 38);
        glassy(&mut v.widgets.active, 54);
        glassy(&mut v.widgets.open, 44);
        v.widgets.noninteractive.bg_stroke = Stroke::new(1.0, Color32::from_white_alpha(30));
        v.widgets.noninteractive.corner_radius = CornerRadius::same(8);
        v.widgets.inactive.fg_stroke = Stroke::new(1.0, Color32::from_rgb(235, 240, 248));
        v.widgets.hovered.fg_stroke = Stroke::new(1.5, Color32::WHITE);
    }
}

// ---- the window ---------------------------------------------------------------------------

/// Behind everything: the window itself, a dark tint the desktop shows through (`opacity`:
/// 0 = clear … 1 = solid).
pub fn backdrop(ctx: &egui::Context, opacity: f32) {
    let rect = ctx.content_rect();
    let painter = ctx.layer_painter(egui::LayerId::background());
    painter.rect_filled(rect, 0.0, Color32::from_rgba_unmultiplied(22, 24, 30, (opacity.clamp(0.0, 1.0) * 255.0) as u8));
}

/// The shapes of a glass surface over `rect`: shadow, the landscape blurred, a tint, a light
/// edge (stronger at the top) and a sheen.
pub fn glass_shapes(ctx: &egui::Context, rect: Rect, radius: f32, strength: f32, edge: f32, tint: Option<Color32>) -> Shape {
    let _ = ctx;
    let r = CornerRadius::same(radius as u8);
    let mut shapes = Vec::new();
    // soft shadow
    for i in 1..=4 {
        let grow = i as f32 * 2.0;
        shapes.push(Shape::rect_filled(rect.translate(Vec2::new(0.0, 3.0)).expand(grow), CornerRadius::same((radius + grow) as u8), Color32::from_black_alpha((14.0 / i as f32 * strength * edge) as u8)));
    }
    // the glass itself: a translucent surface over what's behind (the window's tint, the desktop)
    shapes.push(Shape::rect_filled(rect, r, Color32::from_rgba_unmultiplied(60, 64, 76, 110)));
    // tint and sheen
    shapes.push(Shape::rect_filled(rect, r, Color32::from_rgba_unmultiplied(255, 255, 255, (16.0 * strength) as u8)));
    // a color of its own: a wash from the top, fading out downwards
    if let Some(c) = tint {
        let mesh_rect = Rect::from_min_max(rect.min, Pos2::new(rect.max.x, rect.min.y + rect.height().min(220.0)));
        shapes.push(Shape::rect_filled(rect, r, Color32::from_rgba_unmultiplied(c.r(), c.g(), c.b(), 22)));
        let mut mesh = egui::Mesh::default();
        let top = Color32::from_rgba_unmultiplied(c.r(), c.g(), c.b(), 70);
        let bottom = Color32::from_rgba_unmultiplied(c.r(), c.g(), c.b(), 0);
        let inset = mesh_rect.shrink2(Vec2::new(radius * 0.3, 0.0));
        let inset = Rect::from_min_max(Pos2::new(inset.min.x, inset.min.y + radius * 0.3), inset.max);
        mesh.colored_vertex(inset.left_top(), top);
        mesh.colored_vertex(inset.right_top(), top);
        mesh.colored_vertex(inset.left_bottom(), bottom);
        mesh.colored_vertex(inset.right_bottom(), bottom);
        mesh.add_triangle(0, 1, 2);
        mesh.add_triangle(1, 2, 3);
        shapes.push(Shape::rect_filled(Rect::from_min_max(rect.min, Pos2::new(rect.max.x, inset.min.y + 1.0)), CornerRadius { nw: radius as u8, ne: radius as u8, sw: 0, se: 0 }, top));
        shapes.push(Shape::mesh(mesh));
    }
    let sheen = Rect::from_min_max(rect.min, Pos2::new(rect.max.x, rect.min.y + rect.height().min(60.0) * 0.5));
    shapes.push(Shape::rect_filled(sheen, CornerRadius { nw: radius as u8, ne: radius as u8, sw: 0, se: 0 }, Color32::from_white_alpha((10.0 * strength) as u8)));
    // edges: bright outline, a brighter top highlight
    shapes.push(Shape::rect_stroke(rect, r, Stroke::new(1.0, Color32::from_white_alpha((70.0 * strength * edge) as u8)), StrokeKind::Inside));
    shapes.push(Shape::line_segment([Pos2::new(rect.min.x + radius, rect.min.y + 0.5), Pos2::new(rect.max.x - radius, rect.min.y + 0.5)],
                                    Stroke::new(1.0, Color32::from_white_alpha((150.0 * strength * edge) as u8))));
    Shape::Vec(shapes)
}

/// A glass container around `add`.
/// Panels inside a window: subtle edges (the window's own glass keeps the bright ones).
pub fn glass<R>(ui: &mut egui::Ui, radius: f32, margin: f32, add: impl FnOnce(&mut egui::Ui) -> R) -> egui::InnerResponse<R> {
    glass_with(ui, radius, margin, 0.35, None, add)
}

/// A glass panel washed with a color (a strip's color).
pub fn glass_tinted<R>(ui: &mut egui::Ui, radius: f32, margin: f32, tint: Option<Color32>, add: impl FnOnce(&mut egui::Ui) -> R) -> egui::InnerResponse<R> {
    glass_with(ui, radius, margin, 0.35, tint, add)
}

/// The outermost glass of a window: full edges.
pub fn glass_window<R>(ui: &mut egui::Ui, radius: f32, margin: f32, add: impl FnOnce(&mut egui::Ui) -> R) -> egui::InnerResponse<R> {
    glass_with(ui, radius, margin, 1.0, None, add)
}

fn glass_with<R>(ui: &mut egui::Ui, radius: f32, margin: f32, edge: f32, tint: Option<Color32>, add: impl FnOnce(&mut egui::Ui) -> R) -> egui::InnerResponse<R> {
    let slot = ui.painter().add(Shape::Noop);
    let response = egui::Frame::new().inner_margin(margin).corner_radius(radius).show(ui, add);
    let rect = response.response.rect;
    ui.painter().set(slot, glass_shapes(ui.ctx(), rect, radius, 1.0, edge, tint));
    response
}
