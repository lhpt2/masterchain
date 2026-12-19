//! JSFX graphics: shown here, rendered by the service; their menus.

use super::*;

impl App {
    /// An effect's own graphics: rendered by the service, shown here, input passed back.
    pub(super) fn gfx_view(&mut self, ui: &mut egui::Ui, id: Uuid, requested: (u32, u32), fill: bool) {
        let size = if fill {
            ui.available_size().max(egui::vec2(120.0, 80.0))
        } else {
            egui::vec2(requested.0 as f32, requested.1 as f32)
        };
        let (rect, response) = ui.allocate_exact_size(size, egui::Sense::click_and_drag());
        if response.clicked() || response.drag_started() || response.secondary_clicked() {
            self.gfx_focus = Some(id);
        }
        let focused = self.gfx_focus == Some(id);
        let ppp = ui.ctx().pixels_per_point();
        let (input, keys) = ui.input(|i| {
            let m = i.modifiers;
            let mods = ((m.shift as u32) * masterchain_ysfx::MOD_SHIFT) | ((m.ctrl as u32) * masterchain_ysfx::MOD_CTRL) | ((m.alt as u32) * masterchain_ysfx::MOD_ALT) | ((m.mac_cmd as u32) * masterchain_ysfx::MOD_SUPER);
            let pos = i.pointer.latest_pos().map_or(egui::pos2(-1.0, -1.0), |p| ((p - rect.min) * ppp).to_pos2());
            // Held now, or pressed during this frame (a quick click is shorter than a frame).
            let down = |button: egui::PointerButton| i.pointer.button_down(button) || i.pointer.button_pressed(button);
            let buttons = ((down(egui::PointerButton::Primary) as u32) * masterchain_ysfx::BUTTON_LEFT)
                | ((down(egui::PointerButton::Middle) as u32) * masterchain_ysfx::BUTTON_MIDDLE)
                | ((down(egui::PointerButton::Secondary) as u32) * masterchain_ysfx::BUTTON_RIGHT);
            let over = i.pointer.latest_pos().is_some_and(|p| rect.contains(p));
            // The button states between this frame's presses and releases: a double click (or a
            // click and a release) within one frame would otherwise reach the effect as one press.
            let mut state = ((i.pointer.button_down(egui::PointerButton::Primary) as u32) * masterchain_ysfx::BUTTON_LEFT)
                | ((i.pointer.button_down(egui::PointerButton::Middle) as u32) * masterchain_ysfx::BUTTON_MIDDLE)
                | ((i.pointer.button_down(egui::PointerButton::Secondary) as u32) * masterchain_ysfx::BUTTON_RIGHT);
            let mut steps: Vec<u32> = Vec::new();
            for event in i.events.iter().rev() {
                if let egui::Event::PointerButton { button, pressed, .. } = event {
                    let bit = match button {
                        egui::PointerButton::Primary => masterchain_ysfx::BUTTON_LEFT,
                        egui::PointerButton::Middle => masterchain_ysfx::BUTTON_MIDDLE,
                        egui::PointerButton::Secondary => masterchain_ysfx::BUTTON_RIGHT,
                        _ => continue,
                    };
                    // Before this event the button was the other way round.
                    state = if *pressed { state & !bit } else { state | bit };
                    steps.push(state);
                }
            }
            steps.reverse();
            // The first step is the state before the frame's first event: the effect saw it already.
            let steps = if over || i.pointer.any_down() { steps.into_iter().skip(1).map(|s| s.to_string()).collect::<Vec<_>>().join(",") } else { String::new() };
            let steps = if steps.is_empty() { "-".to_string() } else { steps };
            let (wheel, hwheel) = if over { (i.smooth_scroll_delta().y / 50.0, i.smooth_scroll_delta().x / 50.0) } else { (0.0, 0.0) };
            let mut keys = Vec::new();
            if focused {
                for event in &i.events {
                    match event {
                        egui::Event::Text(text) => {
                            for c in text.chars() {
                                keys.push(format!("{mods}:{}:1", c as u32));
                                keys.push(format!("{mods}:{}:0", c as u32));
                            }
                        }
                        egui::Event::Key { key, pressed, modifiers, .. } => {
                            let code = key_code(*key, modifiers.ctrl || modifiers.alt);
                            if let Some(code) = code {
                                keys.push(format!("{mods}:{code}:{}", *pressed as u8));
                            }
                        }
                        _ => {}
                    }
                }
            }
            let input = format!(
                "{} {} {} {:.0} {:.0} {buttons} {mods} {wheel:.3} {hwheel:.3} {} {} {steps}",
                (size.x * ppp) as u32,
                (size.y * ppp) as u32,
                ppp,
                pos.x,
                pos.y,
                focused as u8,
                over as u8
            );
            (input, keys)
        });
        // While an effect's menu is open its graphics wait for the choice: no new frames.
        let answer = if self.gfx_menu.is_some() {
            Ok(String::new())
        } else {
            self.client.request(&format!("gfx {id} {input} {}", keys.join(" ")))
        };
        if let Some(menu) = answer.as_deref().ok().and_then(|a| a.strip_prefix("menu ")) {
            let mut parts = menu.splitn(3, ' ');
            let x: f32 = parts.next().and_then(|v| v.parse().ok()).unwrap_or(0.0);
            let y: f32 = parts.next().and_then(|v| v.parse().ok()).unwrap_or(0.0);
            let spec = parts.next().unwrap_or("");
            self.gfx_menu = Some(GfxMenu { slot: id, position: rect.min + egui::vec2(x, y) / ppp, items: parse_menu(spec), shown: false });
        }
        if self.gfx_menu.as_ref().is_some_and(|m| m.slot == id) {
            self.show_gfx_menu(&response);
        }
        let parts: Vec<String> = answer.as_deref().unwrap_or("").splitn(5, ' ').map(str::to_string).collect();
        if let [w, h, changed, _fps, path] = parts.as_slice() {
            let (w, h): (usize, usize) = (w.parse().unwrap_or(0), h.parse().unwrap_or(0));
            if changed == "1" || !self.textures.contains_key(&id) {
                if let Ok(mut pixels) = std::fs::read(path) {
                    if pixels.len() == w * h * 4 && w > 0 {
                        for px in pixels.as_chunks_mut::<4>().0 {
                            px.swap(0, 2); // BGRA → RGBA
                            px[3] = 255;
                        }
                        let image = egui::ColorImage::from_rgba_unmultiplied([w, h], &pixels);
                        match self.textures.get_mut(&id) {
                            Some(texture) => texture.set(image, egui::TextureOptions::LINEAR),
                            None => {
                                let texture = ui.ctx().load_texture(format!("gfx-{id}"), image, egui::TextureOptions::LINEAR);
                                self.textures.insert(id, texture);
                            }
                        }
                    }
                }
            }
        } else if let Err(e) = answer {
            ui.painter().text(rect.center(), egui::Align2::CENTER_CENTER, e, egui::FontId::default(), ui.visuals().warn_fg_color);
        }
        if let Some(texture) = self.textures.get(&id) {
            let uv = egui::Rect::from_min_max(egui::pos2(0.0, 0.0), egui::pos2(1.0, 1.0));
            ui.painter().image(texture.id(), rect, uv, egui::Color32::WHITE);
        }
        if focused {
            ui.painter().rect_stroke(rect, 2.0, ui.visuals().selection.stroke, egui::StrokeKind::Outside);
        }
    }
}

impl App {
    /// The open JSFX menu (an egui menu popup: submenus open on hover); a choice – or none,
    /// when it's closed otherwise – is sent to the effect.
    pub(super) fn show_gfx_menu(&mut self, response: &egui::Response) {
        let Some(menu) = &mut self.gfx_menu else { return };
        let open = (!menu.shown).then_some(egui::SetOpenCommand::Bool(true));
        menu.shown = true;
        let (slot, position, items) = (menu.slot, menu.position, menu.items.clone());
        let popup_id = response.id.with("gfx-menu");
        let shown = egui::Popup::from_response(response)
            .kind(egui::PopupKind::Menu)
            .id(popup_id)
            .at_position(position)
            .open_memory(open)
            .close_behavior(egui::PopupCloseBehavior::CloseOnClick)
            .show(|ui| {
                ui.set_min_width(180.0);
                menu_items(ui, &items)
            });
        let chosen = shown.and_then(|r| r.inner);
        let closed = !egui::Popup::is_id_open(&response.ctx, popup_id);
        let choice = chosen.or(closed.then_some(0));
        if let Some(choice) = choice {
            egui::Popup::close_id(&response.ctx, popup_id);
            self.gfx_menu = None;
            if let Err(e) = self.client.request(&format!("gfx-menu {slot} {choice}")) {
                self.error = Some(e);
            }
        }
    }
}
