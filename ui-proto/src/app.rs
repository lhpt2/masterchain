//! The windows: the menu panel is the main window (on the Mac it is the menu bar's panel); the
//! others are windows of their own (viewports), as on the Mac.

use crate::model::{ChainKey, MixerTab, Model};
use eframe::egui;
use std::time::Instant;

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
pub enum Window {
    Mixer,
    Effects,
    Overview,
    Settings,
    About,
}

pub struct App {
    pub model: Model,
    pub started: Instant,
    pub open: Vec<Window>,
    pub mixer_tab: MixerTab,
    pub effects_chain: ChainKey,
    pub effects_slot: Option<u64>,
    pub browser_open: bool,
    pub browser_query: String,
    pub settings_category: usize,
    pub settings_search: String,
    pub launched: bool,
    /// Workspace sketch: the strips unfolded into their plugin column (by strip key: a source's
    /// or a mix's id, outputs from `PAIR_KEY`).
    pub expanded: std::collections::BTreeSet<u64>,
    pub layout: &'static str,
}

pub const PAIR_KEY: u64 = 1_000_000;

impl App {
    pub fn new() -> Self {
        let mut app = Self::empty();
        // For trying a window straight away: MC_PROTO_OPEN=mixer,matrix,graph,rules,effects,overview,settings,about
        for name in std::env::var("MC_PROTO_OPEN").unwrap_or_default().split(',') {
            match name.trim() {
                "mixer" => app.show_mixer(MixerTab::Mixer),
                "matrix" => app.show_mixer(MixerTab::Matrix),
                "graph" => app.show_mixer(MixerTab::Graph),
                "rules" => app.show_mixer(MixerTab::Rules),
                "effects" => app.show_effects(ChainKey::Pair(0), None),
                "overview" => app.show(Window::Overview),
                "settings" => app.show(Window::Settings),
                "about" => app.show(Window::About),
                "workspace" => {
                    app.show_mixer(MixerTab::Mixer);
                    crate::mixer::apply_layout(&mut app, "Vocal channel open");
                }
                _ => {}
            }
        }
        app
    }

    fn empty() -> Self {
        App {
            model: Model::demo(),
            started: Instant::now(),
            open: Vec::new(),
            mixer_tab: MixerTab::Mixer,
            effects_chain: ChainKey::Pair(0),
            effects_slot: None,
            browser_open: false,
            browser_query: String::new(),
            settings_category: 0,
            settings_search: String::new(),
            launched: false,
            expanded: Default::default(),
            layout: "Mixer",
        }
    }

    pub fn now(&self) -> f64 {
        self.started.elapsed().as_secs_f64()
    }

    pub fn show(&mut self, window: Window) {
        if !self.open.contains(&window) {
            self.open.push(window);
        }
    }

    pub fn show_mixer(&mut self, tab: MixerTab) {
        self.mixer_tab = tab;
        self.show(Window::Mixer);
    }

    pub fn show_effects(&mut self, chain: ChainKey, slot: Option<u64>) {
        self.effects_chain = chain;
        self.effects_slot = slot.or_else(|| self.model.chain(chain).first().map(|s| s.id));
        self.show(Window::Effects);
    }

    fn title(window: Window) -> &'static str {
        match window {
            Window::Mixer => "Mixer",
            Window::Effects => "Effects",
            Window::Overview => "Overview",
            Window::Settings => "MasterChain Settings",
            Window::About => "About MasterChain",
        }
    }

    fn size(window: Window) -> [f32; 2] {
        match window {
            Window::Mixer => [1420.0, 760.0],
            Window::Effects => [960.0, 680.0],
            Window::Overview => [1100.0, 760.0],
            Window::Settings => [760.0, 520.0],
            Window::About => [520.0, 560.0],
        }
    }
}

impl eframe::App for App {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        let now = self.now();
        // "Waiting for Core Audio" for the first moment, then audio starts (simulated).
        if !self.launched && now > 1.2 {
            self.launched = true;
            self.model.start(now);
        }
        self.model.tick(now);
        // undo history: a step once an edit is let go; ⌘Z / ⇧⌘Z (Ctrl on Linux)
        if !ctx.input(|i| i.pointer.any_down()) {
            self.model.record_if_changed();
        }
        let (undo, redo) = ctx.input(|i| (i.modifiers.command && !i.modifiers.shift && i.key_pressed(egui::Key::Z), i.modifiers.command && i.modifiers.shift && i.key_pressed(egui::Key::Z)));
        if undo { self.model.undo(); }
        if redo { self.model.redo(); }

        crate::theme::backdrop(&ctx);
        egui::CentralPanel::default().show(ui, |ui| {
            egui::ScrollArea::vertical().show(ui, |ui| {
                crate::theme::glass_window(ui, 18.0, 14.0, |ui| crate::menu::panel(self, ui));
            });
        });

        let windows = std::mem::take(&mut self.open);
        let mut kept = Vec::new();
        for window in windows {
            let id = egui::ViewportId::from_hash_of(format!("{window:?}"));
            // Beside the menu panel (a window manager may place them itself).
            let builder = egui::ViewportBuilder::default().with_title(Self::title(window)).with_inner_size(Self::size(window)).with_position([490.0, 0.0]);
            let open = ctx.show_viewport_immediate(id, builder, |ui, _| {
                crate::theme::backdrop(ui.ctx());
                match window {
                    Window::Mixer => crate::mixer::window(self, ui),
                    Window::Effects => crate::effects::window(self, ui),
                    Window::Overview => crate::other::overview(self, ui),
                    Window::Settings => crate::other::settings(self, ui),
                    Window::About => crate::other::about(self, ui),
                }
                !ui.ctx().input(|i| i.viewport().close_requested())
            });
            if open {
                kept.push(window);
            }
        }
        for w in std::mem::take(&mut self.open) {
            if !kept.contains(&w) {
                kept.push(w);
            }
        }
        self.open = kept;
        ctx.request_repaint_after(std::time::Duration::from_millis(33));
    }
}
