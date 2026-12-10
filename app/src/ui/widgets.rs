//! The reusable widgets of docs/ui-spec/components.md.

#![allow(dead_code)] // shared with ui-proto; not every part is used here yet
use eframe::egui::{self, Color32, Pos2, Rect, Response, Sense, Stroke, StrokeKind, Ui, Vec2};

pub fn rgb(c: Option<[u8; 3]>) -> Option<Color32> {
    c.map(|[r, g, b]| Color32::from_rgb(r, g, b))
}

pub fn accent(ui: &Ui) -> Color32 {
    ui.visuals().selection.bg_fill
}

pub fn secondary(ui: &Ui) -> Color32 {
    ui.visuals().weak_text_color()
}

pub fn db_text(db: f32, min: f32) -> String {
    if db <= min + 0.01 { "-∞ dB".into() } else { format!("{:+.1} dB", db) }
}

/// Fourth-root travel of a fader (docs/ui-spec/components.md, Fader).
pub fn fader_position(db: f32, min: f32, max: f32) -> f32 {
    if db <= min {
        return 0.0;
    }
    let top = 10f32.powf(max / 20.0);
    let bottom = (10f32.powf(min / 20.0) / top).powf(0.25);
    let root = (10f32.powf(db / 20.0) / top).powf(0.25);
    ((root - bottom) / (1.0 - bottom)).clamp(0.0, 1.0)
}

pub fn fader_db(position: f32, min: f32, max: f32) -> f32 {
    if position <= 0.0005 {
        return min;
    }
    let top = 10f32.powf(max / 20.0);
    let bottom = (10f32.powf(min / 20.0) / top).powf(0.25);
    let root = bottom + position * (1.0 - bottom);
    (20.0 * (root.powi(4) * top).max(1e-9).log10()).clamp(min, max)
}

/// A vertical fader in dB with its scale on the left. ⌥/⇧ (Alt/Shift) while dragging: 10× finer;
/// a detent at 0 dB; double-click: 0 dB; scroll: changes it.
pub fn fader(ui: &mut Ui, db: &mut f32, min: f32, max: f32, accent_color: Color32, height: f32, help: &str) -> Response {
    let width = 46.0;
    let (rect, mut response) = ui.allocate_exact_size(Vec2::new(width, height), Sense::click_and_drag());
    let track = Rect::from_center_size(Pos2::new(rect.right() - 12.0, rect.center().y), Vec2::new(4.0, height - 24.0));
    let travel = track.height();
    let id = response.id;
    if response.drag_started() {
        ui.memory_mut(|m| m.data.insert_temp(id, *db));
    }
    if response.dragged() {
        let fine = ui.input(|i| i.modifiers.alt || i.modifiers.shift);
        let dy = response.drag_delta().y * if fine { 0.1 } else { 1.0 };
        let mut position = fader_position(*db, min, max) - dy / travel;
        let unity = fader_position(0.0, min, max);
        if !fine && (min..=max).contains(&0.0) && (position - unity).abs() < 0.012 {
            position = unity;
        }
        *db = fader_db(position.clamp(0.0, 1.0), min, max);
        response.mark_changed();
    }
    if response.double_clicked() {
        *db = 0.0f32.clamp(min, max);
        response.mark_changed();
    } else if response.clicked() {
        if let Some(p) = response.interact_pointer_pos() {
            let pos = ((track.bottom() - p.y) / travel).clamp(0.0, 1.0);
            *db = fader_db(pos, min, max);
            response.mark_changed();
        }
    }
    if response.hovered() {
        let scroll = ui.input(|i| i.smooth_scroll_delta.y);
        if scroll != 0.0 {
            let fine = ui.input(|i| i.modifiers.alt);
            *db = fader_db((fader_position(*db, min, max) + scroll / 600.0 * if fine { 0.2 } else { 1.0 }).clamp(0.0, 1.0), min, max);
            response.mark_changed();
        }
    }
    let painter = ui.painter_at(rect.expand(30.0));
    let text = secondary(ui);
    // scale
    for mark in [12.0, 6.0, 0.0, -6.0, -12.0, -24.0, -40.0f32] {
        if mark > max || mark < min {
            continue;
        }
        let y = track.bottom() - fader_position(mark, min, max) * travel;
        painter.line_segment([Pos2::new(track.left() - 8.0, y), Pos2::new(track.left() - 3.0, y)], Stroke::new(1.0, text));
        painter.text(Pos2::new(track.left() - 10.0, y), egui::Align2::RIGHT_CENTER, format!("{}", mark as i32), egui::FontId::proportional(9.0), text);
    }
    painter.text(Pos2::new(track.left() - 10.0, track.bottom()), egui::Align2::RIGHT_CENTER, "-∞", egui::FontId::proportional(9.0), text);
    painter.rect_filled(track, 2.0, ui.visuals().extreme_bg_color);
    // cap
    let y = track.bottom() - fader_position(*db, min, max) * travel;
    let cap = Rect::from_center_size(Pos2::new(track.center().x, y), Vec2::new(22.0, 30.0));
    painter.rect_filled(cap, 3.0, Color32::from_gray(45));
    painter.rect_stroke(cap, 3.0, Stroke::new(1.0, Color32::from_gray(90)), StrokeKind::Inside);
    painter.line_segment([Pos2::new(cap.left() + 3.0, y), Pos2::new(cap.right() - 3.0, y)], Stroke::new(2.0, accent_color));
    if response.dragged() {
        let start: f32 = ui.memory(|m| m.data.get_temp(id)).unwrap_or(*db);
        painter.text(Pos2::new(cap.center().x, cap.top() - 4.0), egui::Align2::CENTER_BOTTOM,
                     format!("{}  Δ {:+.1} dB", db_text(*db, min), *db - start), egui::FontId::proportional(10.0), ui.visuals().strong_text_color());
    }
    response.on_hover_text(format!("{} – {help} ⌥ or ⇧ while dragging: fine.", db_text(*db, min)))
}

/// A small rotary knob: drag up/down (Alt: finer), scroll, double-click for the default.
pub fn knob(ui: &mut Ui, value: &mut f32, min: f32, max: f32, default: f32, size: f32) -> Response {
    let (rect, mut response) = ui.allocate_exact_size(Vec2::splat(size), Sense::click_and_drag());
    let span = max - min;
    if response.dragged() {
        let fine = ui.input(|i| i.modifiers.alt);
        *value = (*value - response.drag_delta().y / 150.0 * span * if fine { 0.1 } else { 1.0 }).clamp(min, max);
        response.mark_changed();
    }
    if response.hovered() {
        let scroll = ui.input(|i| i.smooth_scroll_delta.y);
        if scroll != 0.0 {
            *value = (*value + scroll / 300.0 * span).clamp(min, max);
            response.mark_changed();
        }
    }
    if response.double_clicked() {
        *value = default;
        response.mark_changed();
    }
    let t = (*value - min) / span;
    let painter = ui.painter();
    let c = rect.center();
    let r = size / 2.0 - 1.0;
    painter.circle_filled(c, r, ui.visuals().widgets.inactive.bg_fill);
    painter.circle_stroke(c, r, Stroke::new(1.0, secondary(ui)));
    let start = std::f32::consts::PI * 0.75;
    let points: Vec<Pos2> = (0..=24)
        .map(|i| {
            let a = start + (i as f32 / 24.0) * t * std::f32::consts::PI * 1.5;
            c + Vec2::new(a.cos(), a.sin()) * (r - 2.0)
        })
        .collect();
    painter.add(egui::Shape::line(points, Stroke::new(2.0, accent(ui))));
    let a = start + t * std::f32::consts::PI * 1.5;
    painter.line_segment([c, c + Vec2::new(a.cos(), a.sin()) * (r - 3.0)], Stroke::new(1.5, ui.visuals().strong_text_color()));
    response
}

fn meter_position(level: f32) -> f32 {
    let db = if level > 0.0 { (20.0 * level.log10()).max(-60.0) } else { -60.0 };
    ((db + 60.0) / 66.0).clamp(0.0, 1.0)
}

fn meter_color(position: f32) -> Color32 {
    let zero = meter_position(1.0);
    let minus6 = meter_position(0.5);
    if position >= zero { Color32::from_rgb(230, 60, 50) } else if position >= minus6 { Color32::from_rgb(230, 200, 50) } else { Color32::from_rgb(80, 200, 90) }
}

/// A vertical meter, −60 … +6 dBFS; the RMS solid, the peak lighter above it; a peak-hold line
/// (1.5 s, then falling).
pub fn level_meter(ui: &mut Ui, key: &str, level: f32, rms: Option<f32>, width: f32, height: f32, holds: &mut std::collections::BTreeMap<String, (f32, f64)>, now: f64) {
    let (rect, response) = ui.allocate_exact_size(Vec2::new(width, height), Sense::hover());
    let painter = ui.painter();
    painter.rect_filled(rect, width / 2.0, ui.visuals().extreme_bg_color);
    let peak = meter_position(level);
    let bar = |p: f32| Rect::from_min_max(Pos2::new(rect.left(), rect.bottom() - p * height), rect.max);
    painter.rect_filled(bar(peak), width / 2.0, meter_color(peak).gamma_multiply(if rms.is_some() { 0.45 } else { 1.0 }));
    if let Some(rms) = rms {
        let p = meter_position(rms);
        painter.rect_filled(bar(p), width / 2.0, meter_color(p));
    }
    let entry = holds.entry(key.to_string()).or_insert((0.0, now));
    if level >= entry.0 {
        *entry = (level, now);
    }
    let falling = now - entry.1 - 1.5;
    let held = if falling > 0.0 { entry.0 * 10f32.powf(-(falling.min(5.0)) as f32) } else { entry.0 };
    if meter_position(held) > 0.0 {
        let y = rect.bottom() - meter_position(held) * height;
        painter.line_segment([Pos2::new(rect.left(), y), Pos2::new(rect.right(), y)],
                             Stroke::new(2.0, if held >= 1.0 { Color32::RED } else { ui.visuals().strong_text_color() }));
    }
    response.on_hover_text(format!("{:.1} dB", if level > 0.0 { 20.0 * level.log10() } else { -60.0 }));
}

/// Loudness: short-term (3 s) as the bar, momentary (400 ms) as a line.
pub fn loudness_meter(ui: &mut Ui, momentary: f32, short_term: f32, height: f32) {
    let (rect, response) = ui.allocate_exact_size(Vec2::new(4.0, height), Sense::hover());
    let painter = ui.painter();
    let pos = |lufs: f32| meter_position(10f32.powf(lufs / 20.0));
    painter.rect_filled(rect, 2.0, ui.visuals().extreme_bg_color);
    painter.rect_filled(Rect::from_min_max(Pos2::new(rect.left(), rect.bottom() - pos(short_term) * height), rect.max), 2.0, Color32::from_rgb(110, 150, 230));
    let y = rect.bottom() - pos(momentary) * height;
    painter.line_segment([Pos2::new(rect.left() - 1.0, y), Pos2::new(rect.right() + 1.0, y)], Stroke::new(1.5, Color32::WHITE));
    response.on_hover_text(format!("Loudness (EBU R 128): short-term (3 s) {short_term:.1} LUFS, momentary (400 ms) {momentary:.1} LUFS"));
}

/// The clip lamp: the highest peak since the last click; red once 0 dBFS was reached, until clicked.
pub fn peak_readout(ui: &mut Ui, key: &str, level: f32, clips: &mut Vec<String>, highest: &mut std::collections::BTreeMap<String, (f32, f64)>) {
    let hkey = format!("peak:{key}");
    let entry = highest.entry(hkey.clone()).or_insert((0.0, 0.0));
    entry.0 = entry.0.max(level);
    if level >= 1.0 && !clips.iter().any(|c| c == key) {
        clips.push(key.to_string());
    }
    let clipped = clips.iter().any(|c| c == key);
    let text = if entry.0 > 0.00001 { format!("{:.1}", 20.0 * entry.0.log10()) } else { "–".into() };
    let fill = if clipped { Color32::RED } else { ui.visuals().widgets.inactive.bg_fill };
    let button = egui::Button::new(egui::RichText::new(text).size(9.0).color(if clipped { Color32::WHITE } else { secondary(ui) }))
        .fill(fill)
        .corner_radius(8.0)
        .min_size(Vec2::new(28.0, 14.0));
    if ui.add(button).on_hover_text("Highest peak since the last click (dBFS); red: it reached 0 dBFS. Click to reset.").clicked() {
        highest.insert(hkey, (0.0, 0.0));
        clips.retain(|c| c != key);
    }
}

/// A matrix cell: a filled rounded square when on, an outline when off; blocked: dimmed, no click.
pub fn matrix_cell(ui: &mut Ui, on: bool, color: Option<Color32>, blocked: bool, size: Vec2) -> Response {
    let (rect, response) = ui.allocate_exact_size(size, if blocked { Sense::hover() } else { Sense::click() });
    let painter = ui.painter();
    painter.rect_filled(rect, 0.0, ui.visuals().faint_bg_color);
    let inner = Rect::from_center_size(rect.center(), Vec2::splat((size.y - 10.0).max(8.0)));
    let alpha = if blocked { 0.4 } else { 1.0 };
    if on {
        painter.rect_filled(inner, 4.0, color.unwrap_or(accent(ui)).gamma_multiply(alpha));
    } else {
        painter.rect_stroke(inner, 4.0, Stroke::new(1.0, secondary(ui).gamma_multiply(alpha)), StrokeKind::Inside);
    }
    painter.line_segment([rect.left_top(), rect.left_bottom()], Stroke::new(1.0, secondary(ui).gamma_multiply(0.4)));
    if response.hovered() && !blocked {
        ui.ctx().set_cursor_icon(egui::CursorIcon::PointingHand);
    }
    response
}

/// The power button of an effect or a chain: green when on.
pub fn power(ui: &mut Ui, on: bool, help: &str) -> bool {
    let color = if on { Color32::from_rgb(90, 200, 100) } else { secondary(ui) };
    ui.add(egui::Button::new(egui::RichText::new("\u{e3da}").color(color)).frame(false)).on_hover_text(help).clicked()
}

pub fn letter_button(ui: &mut Ui, letter: &str, on: bool, on_color: Color32, help: &str) -> bool {
    let button = egui::Button::new(egui::RichText::new(letter).strong().color(if on { Color32::BLACK } else { ui.visuals().text_color() }))
        .fill(if on { on_color } else { ui.visuals().widgets.inactive.bg_fill })
        .min_size(Vec2::new(20.0, 18.0));
    ui.add(button).on_hover_text(help).clicked()
}

/// Balance/pan: drag; double-click or middle-click: centre.
pub fn pan(ui: &mut Ui, value: &mut f32, stereo: bool, width: f32) -> Response {
    let (rect, mut response) = ui.allocate_exact_size(Vec2::new(width, 16.0), Sense::click_and_drag());
    if response.dragged() {
        *value = (*value + response.drag_delta().x / width * 2.0).clamp(-1.0, 1.0);
        response.mark_changed();
    }
    if response.double_clicked() || response.middle_clicked() {
        *value = 0.0;
        response.mark_changed();
    }
    let painter = ui.painter();
    painter.rect_filled(rect, 3.0, ui.visuals().extreme_bg_color);
    let x = rect.center().x + *value * rect.width() / 2.0;
    painter.rect_filled(Rect::from_min_max(Pos2::new(rect.center().x.min(x), rect.top()), Pos2::new(rect.center().x.max(x), rect.bottom())), 3.0, accent(ui).gamma_multiply(0.6));
    let text = if value.abs() < 0.01 { "C".to_string() } else if *value < 0.0 { format!("L {}", (-*value * 100.0).round()) } else { format!("R {}", (*value * 100.0).round()) };
    painter.text(rect.center(), egui::Align2::CENTER_CENTER, text, egui::FontId::proportional(10.0), ui.visuals().text_color());
    response.on_hover_text(if stereo { "Balance (double-click or middle-click: middle)" } else { "Pan (double-click or middle-click: middle)" })
}

/// An (i): its text at once on hover, and on click.
pub fn info_badge(ui: &mut Ui, text: &str) {
    let response = ui.add(egui::Label::new(egui::RichText::new("\u{e2ce}").color(secondary(ui))).sense(Sense::click()));
    let id = response.id.with("open");
    let mut open = ui.memory(|m| m.data.get_temp::<bool>(id)).unwrap_or(false);
    if response.clicked() {
        open = !open;
        ui.memory_mut(|m| m.data.insert_temp(id, open));
    }
    if response.hovered() || open {
        egui::Area::new(id.with("pop"))
            .order(egui::Order::Tooltip)
            .fixed_pos(response.rect.left_bottom() + Vec2::new(0.0, 4.0))
            .show(ui.ctx(), |ui| {
                egui::Frame::popup(ui.style()).show(ui, |ui| {
                    ui.set_max_width(300.0);
                    ui.label(text);
                });
            });
    }
}

pub fn color_dot(ui: &mut Ui, color: Option<Color32>) -> Response {
    let (rect, response) = ui.allocate_exact_size(Vec2::splat(9.0), Sense::click());
    ui.painter().circle_filled(rect.center(), 4.0, color.unwrap_or(secondary(ui)));
    response
}

/// A banner: icon, text, optional button; full width, never wider.
pub fn banner(ui: &mut Ui, color: Color32, text: &str) {
    egui::Frame::new().fill(color.gamma_multiply(0.18)).corner_radius(6.0).inner_margin(6.0).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.add(egui::Label::new(egui::RichText::new(text).color(color)).wrap());
    });
}

/// A row centered in the width it is given: it is laid out where it was last frame, from its
/// width then (the first frame it starts left).
pub fn centered_row<R>(ui: &mut Ui, add: impl FnOnce(&mut Ui) -> R) -> egui::InnerResponse<R> {
    let id = ui.next_auto_id().with("centered-row");
    let last: f32 = ui.ctx().data(|d| d.get_temp(id)).unwrap_or(0.0);
    ui.horizontal(|ui| {
        ui.add_space(((ui.available_width() - last) / 2.0).max(0.0));
        let start = ui.cursor().min.x;
        let inner = add(ui);
        let width = ui.min_rect().max.x - start;
        ui.ctx().data_mut(|d| d.insert_temp(id, width));
        inner
    })
}

/// A toolbar item as in the Mac's menu: an icon above a short title, 55×45.
pub fn tool_button(ui: &mut Ui, icon: &str, title: &str, help: &str) -> Response {
    let (rect, response) = ui.allocate_exact_size(egui::vec2(55.0, 45.0), egui::Sense::click());
    let visuals = ui.style().interact(&response);
    if response.hovered() {
        ui.painter().rect_filled(rect, 8.0, visuals.weak_bg_fill);
    }
    let color = visuals.text_color();
    ui.painter().text(rect.center_top() + egui::vec2(0.0, 15.0), egui::Align2::CENTER_CENTER, icon, egui::FontId::proportional(21.0), color);
    ui.painter().text(rect.center_bottom() - egui::vec2(0.0, 9.0), egui::Align2::CENTER_CENTER, title, egui::FontId::proportional(10.0), color);
    response.on_hover_text(help)
}

/// An on/off switch (iOS style), as the Mac's toggles look.
pub fn switch(ui: &mut Ui, on: &mut bool, help: &str) -> Response {
    let size = egui::vec2(34.0, 20.0);
    let (rect, mut response) = ui.allocate_exact_size(size, egui::Sense::click());
    if response.clicked() {
        *on = !*on;
        response.mark_changed();
    }
    let t = ui.ctx().animate_bool_responsive(response.id, *on);
    let fill = if *on { accent(ui) } else { ui.visuals().widgets.inactive.bg_fill };
    ui.painter().rect_filled(rect, 10.0, fill);
    let x = egui::lerp((rect.left() + 10.0)..=(rect.right() - 10.0), t);
    ui.painter().circle_filled(egui::pos2(x, rect.center().y), 8.0, Color32::WHITE);
    response.on_hover_text(help)
}
