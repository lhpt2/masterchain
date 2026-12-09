//! The look shared with the UI prototype (ui-proto) and after the Mac app: Geist (text), Phosphor (icons), a landscape behind every window and "liquid
//! glass" over it – each glass surface shows the landscape behind it blurred, tinted, with a
//! light edge and a soft shadow.

#![allow(dead_code)] // shared with ui-proto; not every part is used here yet
use eframe::egui::{self, Color32, ColorImage, CornerRadius, FontData, FontDefinitions, FontFamily, FontId, Pos2, Rect, Shape, Stroke, StrokeKind, TextStyle, TextureHandle, TextureOptions, Vec2};
use std::sync::{Arc, OnceLock};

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

// ---- the landscape ------------------------------------------------------------------------

struct Backdrop {
    sharp: TextureHandle,
    blurred: TextureHandle,
    aspect: f32,
}

static BACKDROP: OnceLock<Backdrop> = OnceLock::new();

fn backdrop_textures(ctx: &egui::Context) -> &'static Backdrop {
    BACKDROP.get_or_init(|| {
        let (w, h) = (1600, 1000);
        let image = landscape(w, h);
        let small = blur(&downscale(&image, w, h, 4), w / 4, h / 4, 7, 3);
        let sharp = ctx.load_texture("landscape", ColorImage::from_rgba_unmultiplied([w, h], &image), TextureOptions::LINEAR);
        let blurred = ctx.load_texture("landscape-blurred", ColorImage::from_rgba_unmultiplied([w / 4, h / 4], &small), TextureOptions::LINEAR);
        Backdrop { sharp, blurred, aspect: w as f32 / h as f32 }
    })
}

fn mix(a: [f32; 3], b: [f32; 3], t: f32) -> [f32; 3] {
    let t = t.clamp(0.0, 1.0);
    [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t]
}

fn noise(x: f32, seed: f32) -> f32 {
    let mut v = 0.0;
    let mut amp = 1.0;
    let mut freq = 1.0;
    for i in 0..6 {
        let s = seed + i as f32 * 17.3;
        v += amp * ((x * freq * 1.3 + s).sin() * 0.6 + (x * freq * 2.9 + s * 1.7).sin() * 0.4);
        amp *= 0.5;
        freq *= 2.1;
    }
    v
}

/// A mountain lake at golden hour, painted pixel by pixel (no image file needed).
fn landscape(w: usize, h: usize) -> Vec<u8> {
    let mut px = vec![0u8; w * h * 4];
    let horizon = 0.66;
    let sky_top = [22.0, 40.0, 92.0];
    let sky_mid = [98.0, 120.0, 190.0];
    let sky_low = [246.0, 176.0, 132.0];
    let sun = (0.70, 0.50);
    // mountain layers: far to near
    let layers: [(f32, f32, f32, [f32; 3]); 4] = [
        (0.43, 0.10, 1.0, [150.0, 140.0, 190.0]),
        (0.50, 0.09, 4.0, [96.0, 92.0, 150.0]),
        (0.57, 0.08, 9.0, [52.0, 62.0, 104.0]),
        (0.63, 0.07, 15.0, [22.0, 36.0, 58.0]),
    ];
    let color_at = |x: f32, y: f32| -> [f32; 3] {
        // sky
        let mut c = if y < 0.45 { mix(sky_top, sky_mid, y / 0.45) } else { mix(sky_mid, sky_low, (y - 0.45) / (horizon - 0.45)) };
        let d = ((x - sun.0) * 1.6).hypot(y - sun.1);
        let glow = (1.0 - d * 2.2).max(0.0).powf(2.0);
        c = mix(c, [255.0, 220.0, 170.0], glow * 0.9);
        if d < 0.035 {
            c = mix(c, [255.0, 244.0, 220.0], 1.0 - d / 0.035);
        }
        for (base, amp, seed, color) in layers {
            let ridge = base - amp * (0.5 + 0.5 * noise(x * 3.0, seed)) * 0.9;
            if y > ridge {
                let depth = ((y - ridge) / 0.25).clamp(0.0, 1.0);
                let haze = mix(color, sky_low, 0.25 * (1.0 - depth));
                c = mix(haze, [color[0] * 0.6, color[1] * 0.6, color[2] * 0.6], depth);
            }
        }
        c
    };
    for j in 0..h {
        let y = j as f32 / h as f32;
        for i in 0..w {
            let x = i as f32 / w as f32;
            let c = if y < horizon {
                color_at(x, y)
            } else {
                // the lake: the world mirrored, darker and bluer, gently rippled
                let depth = (y - horizon) / (1.0 - horizon);
                let ripple = (y * 900.0).sin() * 0.003 * (1.0 - depth * 0.5);
                let mirrored = color_at((x + ripple).clamp(0.0, 1.0), horizon - (y - horizon) * 0.9);
                let water = mix(mirrored, [16.0, 34.0, 58.0], 0.35 + depth * 0.45);
                // the sun's path on the water: soft, broken by the waves
                let path = (1.0 - ((x - sun.0).abs() / (0.03 + 0.05 * depth))).max(0.0);
                let waves = (0.5 + 0.5 * (y * 420.0 + (x * 90.0).sin() * 3.0).sin()).powf(4.0);
                let sparkle = path * waves * 0.45 * (1.0 - depth * 0.6);
                mix(water, [255.0, 220.0, 170.0], sparkle)
            };
            let k = (j * w + i) * 4;
            px[k] = c[0] as u8;
            px[k + 1] = c[1] as u8;
            px[k + 2] = c[2] as u8;
            px[k + 3] = 255;
        }
    }
    px
}

fn downscale(src: &[u8], w: usize, h: usize, f: usize) -> Vec<u8> {
    let (sw, sh) = (w / f, h / f);
    let mut out = vec![0u8; sw * sh * 4];
    for j in 0..sh {
        for i in 0..sw {
            let mut acc = [0u32; 4];
            for dj in 0..f {
                for di in 0..f {
                    let k = ((j * f + dj) * w + i * f + di) * 4;
                    for c in 0..4 { acc[c] += src[k + c] as u32; }
                }
            }
            let k = (j * sw + i) * 4;
            for c in 0..4 { out[k + c] = (acc[c] / (f * f) as u32) as u8; }
        }
    }
    out
}

/// Box blur, `passes` times (≈ Gaussian).
fn blur(src: &[u8], w: usize, h: usize, radius: usize, passes: usize) -> Vec<u8> {
    let mut a = src.to_vec();
    let mut b = vec![0u8; a.len()];
    for _ in 0..passes {
        // horizontal
        for j in 0..h {
            for i in 0..w {
                let mut acc = [0u32; 4];
                let mut n = 0;
                for d in i.saturating_sub(radius)..=(i + radius).min(w - 1) {
                    let k = (j * w + d) * 4;
                    for c in 0..4 { acc[c] += a[k + c] as u32; }
                    n += 1;
                }
                let k = (j * w + i) * 4;
                for c in 0..4 { b[k + c] = (acc[c] / n) as u8; }
            }
        }
        // vertical
        for j in 0..h {
            for i in 0..w {
                let mut acc = [0u32; 4];
                let mut n = 0;
                for d in j.saturating_sub(radius)..=(j + radius).min(h - 1) {
                    let k = (d * w + i) * 4;
                    for c in 0..4 { acc[c] += b[k + c] as u32; }
                    n += 1;
                }
                let k = (j * w + i) * 4;
                for c in 0..4 { a[k + c] = (acc[c] / n) as u8; }
            }
        }
    }
    a
}

/// The window's whole area and where the landscape lies in it (scaled to cover it).
fn cover(ctx: &egui::Context, aspect: f32) -> (Rect, Rect) {
    let window = ctx.content_rect();
    let size = if window.width() / window.height() > aspect {
        Vec2::new(window.width(), window.width() / aspect)
    } else {
        Vec2::new(window.height() * aspect, window.height())
    };
    (window, Rect::from_center_size(window.center(), size))
}

fn uv_of(rect: Rect, image: Rect) -> Rect {
    Rect::from_min_max(
        Pos2::new((rect.min.x - image.min.x) / image.width(), (rect.min.y - image.min.y) / image.height()),
        Pos2::new((rect.max.x - image.min.x) / image.width(), (rect.max.y - image.min.y) / image.height()),
    )
}

/// Paints the landscape behind everything in the window.
pub fn backdrop(ctx: &egui::Context) {
    let b = backdrop_textures(ctx);
    let (window, image) = cover(ctx, b.aspect);
    let painter = ctx.layer_painter(egui::LayerId::background());
    painter.image(b.sharp.id(), image, Rect::from_min_max(Pos2::ZERO, Pos2::new(1.0, 1.0)), Color32::WHITE);
    let _ = window;
}

/// The shapes of a glass surface over `rect`: shadow, the landscape blurred, a tint, a light
/// edge (stronger at the top) and a sheen.
pub fn glass_shapes(ctx: &egui::Context, rect: Rect, radius: f32, strength: f32, edge: f32, tint: Option<Color32>) -> Shape {
    let b = backdrop_textures(ctx);
    let (_, image) = cover(ctx, b.aspect);
    let r = CornerRadius::same(radius as u8);
    let mut shapes = Vec::new();
    // soft shadow
    for i in 1..=4 {
        let grow = i as f32 * 2.0;
        shapes.push(Shape::rect_filled(rect.translate(Vec2::new(0.0, 3.0)).expand(grow), CornerRadius::same((radius + grow) as u8), Color32::from_black_alpha((14.0 / i as f32 * strength * edge) as u8)));
    }
    // the blurred landscape, rounded (a textured rounded rect)
    let mut blurred = egui::epaint::RectShape::filled(rect, r, Color32::from_gray(232));
    blurred.brush = Some(Arc::new(egui::epaint::Brush { fill_texture_id: b.blurred.id(), uv: uv_of(rect, image) }));
    shapes.push(Shape::Rect(blurred));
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
