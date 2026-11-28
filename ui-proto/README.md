# MasterChain UI prototype (egui)

MasterChain's macOS interface rebuilt with egui after [`docs/ui-spec`](../docs/ui-spec), to try
it on Linux. It runs on a **simulated model** (`src/model.rs`): mixes, sources, chains and
plugins are made up, the meters move by themselves, nothing plays.

```bash
cargo run -p masterchain-ui-proto
```

Open windows straight away (comma-separated):

```bash
MC_PROTO_OPEN=mixer,effects cargo run -p masterchain-ui-proto
```

Names: `mixer`, `matrix`, `graph`, `rules`, `effects`, `overview`, `settings`, `about`.

**Look:** Geist as the typeface, Phosphor icons (both bundled in `assets/fonts`, OFL and MIT),
and "liquid glass" over a landscape painted by the program itself (`src/theme.rs`): every glass
surface shows the landscape behind it blurred, tinted, with a light edge and a soft shadow.

The main window is the **menu panel** (on the Mac: the menu bar's panel); everything else opens
in windows of their own, as on the Mac. "Prototype: simulate" at the bottom of the panel sets
off states the spec describes (safety mute, an error message, a clip).

| Spec file | Here |
|-----------|------|
| menu-bar.md | `src/menu.rs` – complete |
| mixer-window.md | `src/mixer.rs` – Mixer, Matrix, Graph (click/double-click; no drag & drop yet), Rules |
| effects-window.md | `src/effects.rs` – heading, chain, Interface/Controls/Both, gain staging, plugin browser |
| components.md | `src/widgets.rs` – fader (fourth-root travel, fine drag, 0 dB detent), knob, meters with peak hold, loudness, clip lamp, matrix cell, pan, (i) badge |
| overview.md | `src/other.rs` – columns of the chains above the embedded mixer (no drag & drop yet) |
| settings.md | `src/other.rs` – categories and search; General, Audio, Routing, Mixer, Effects, Windows filled in |
| other.md | About |

Not yet: drag and drop (effects, sources, graph nodes, columns), plugin windows and single
views, scenes' dialogs, the remaining settings categories.
