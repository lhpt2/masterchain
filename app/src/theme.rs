//! Appearance: a "glass" look after macOS' Liquid Glass (translucent material, light edges,
//! capsule controls, soft depth) or egui's classic look; optionally transparent windows, through
//! which the desktop shows (needs a compositor; blur behind the window is up to it).

use eframe::egui::{self, Color32, Margin, Theme};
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
                    crate::look::style(style);
                } else {
                    let a = appearance.background_alpha();
                    let v = &mut style.visuals;
                    v.panel_fill = with_alpha(v.panel_fill, a);
                    v.window_fill = with_alpha(v.window_fill, a.max(230));
                }
            });
        }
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

/// Behind a window's content (glass look): a dark tint, as opaque as set; with transparent
/// windows the desktop shows through it.
pub fn backdrop(ui: &egui::Ui, appearance: &Appearance) {
    if appearance.glass {
        crate::look::backdrop(ui.ctx(), if appearance.transparent { appearance.opacity * 0.6 } else { 1.0 });
    }
}

/// A panel around `add`: glass over the landscape, or a card in the classic look.
pub fn panel<R>(ui: &mut egui::Ui, appearance: &Appearance, add: impl FnOnce(&mut egui::Ui) -> R) -> egui::InnerResponse<R> {
    if appearance.glass {
        crate::look::glass(ui, 12.0, 8.0, add)
    } else {
        card(ui).show(ui, add)
    }
}

/// A card for an effect or slot (classic look).
pub fn card(ui: &egui::Ui) -> egui::Frame {
    let v = ui.visuals();
    egui::Frame::new()
        .fill(v.widgets.noninteractive.bg_fill)
        .stroke(v.widgets.noninteractive.bg_stroke)
        .corner_radius(v.widgets.noninteractive.corner_radius)
        .inner_margin(Margin::symmetric(10, 8))
}

/// The interface fonts: Geist for text, Phosphor for icons (see resources/fonts).
pub fn install_fonts(ctx: &egui::Context) {
    crate::look::install_fonts(ctx);
}
