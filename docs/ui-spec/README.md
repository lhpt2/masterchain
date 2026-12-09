# MasterChain UI specification (framework-independent)

This folder describes MasterChain's macOS user interface (SwiftUI/AppKit, `Sources/MasterChain`)
without relying on any UI framework, so that it can be rebuilt with another one (GTK, Qt, egui,
web, …). It describes **what** is shown, **how it is laid out**, **what each control is bound
to** and **what it does** – not how SwiftUI draws it.

| File | Content |
|------|---------|
| [concepts.md](concepts.md) | The domain: output pairs, mixes, sources, chains, effects, "Everything else", "New applications" |
| [state-and-actions.md](state-and-actions.md) | The state the UI reads and the actions it calls (the view-model contract) |
| [components.md](components.md) | Reusable widgets (fader, knob, meters, matrix cell, banners, menus …) with exact behaviour |
| [menu-bar.md](menu-bar.md) | The menu bar extra: the app's main panel |
| [mixer-window.md](mixer-window.md) | The mixer window and its tabs: Mixer, Matrix, Effects, Graph, Rules |
| [effects-window.md](effects-window.md) | The effects window: chain editor, effect editors, plugin browser, chains/presets menus |
| [plugin-windows.md](plugin-windows.md) | A plugin's own window, the single view (rack), gain staging strips |
| [overview.md](overview.md) | The overview window/overlay: columns and rows of plugins above the mixer |
| [settings.md](settings.md) | The settings window: categories, search, every setting |
| [other.md](other.md) | About, volume HUD, alerts and dialogs, launch, Dock behaviour, shortcuts |

## Conventions

- **Layout trees** are written as indented lists. `Row` = horizontal stack, `Column` = vertical
  stack, `Stack` = layers on top of each other, `Scroll(h|v|both)` = scrolling area,
  `Spacer` = flexible space. Sizes are in points (1 pt = 1 logical pixel).
- **Controls** use the generic types of [components.md](components.md) (e.g. `Fader`, `Knob`,
  `MatrixCell`, `IconButton`, `Toggle`, `Menu`, `Picker(segmented)`).
- **Bindings** are written `→ state.path` (read and written) or `⇐ state.path` (read only);
  **actions** `⇒ action(args)` (see [state-and-actions.md](state-and-actions.md)).
- **Tooltips** are given in quotes after `tip:`. They are part of the design: many explanations
  live only in tooltips. An `(i)` badge (`InfoBadge`) shows its text at once on hover and on
  click, unlike a tooltip.
- **Texts** are the English source strings; every one is translated (German:
  `Resources/de.lproj/Localizable.strings`, keyed by the English text, `%@`/`%lld` placeholders).
- **Icons** are named by meaning, with the SF Symbol used on macOS in brackets, e.g.
  *pin* (`pin` / `pin.fill`). Any icon set with the same meaning will do.
- "Secondary" text = dimmed (≈ 55 % opacity), "tertiary" ≈ 30 %.
- Every value that changes live (meters, latency, idle devices) states its refresh rate.

## Windows at a glance

```
Menu bar icon ──▶ Menu panel (menu-bar.md)
                   ├─ Effects window (effects-window.md) ──▶ Plugin browser (sheet)
                   ├─ Mixer window (mixer-window.md): tabs Mixer | Matrix | Effects | Graph | Rules
                   ├─ Overview (overview.md)  – also as a global overlay (shortcut)
                   ├─ Single views / racks (plugin-windows.md)
                   ├─ Plugin windows (plugin-windows.md)
                   ├─ Settings (settings.md)
                   └─ About (other.md)
```

The app lives in the menu bar. It shows a Dock icon only while one of its main windows
(effects, mixer, settings, overview) is open.
