# Overview

A window with **columns and rows of plugins** (their interfaces) in the upper part and the
**mixer** in the lower part. Also usable as an **overlay** above all apps (global shortcut, like
Spotlight; Esc, the shortcut or clicking elsewhere hides it; the screen behind is dimmed, a
click on it hides the overlay). Opening the app again (Finder, Dock) shows the overview.

```
Column
  OverviewColumns (upper part)
    Row (top bar)
      Grip (drag moves the window: "Drag to move the window (⌘-drag anywhere works too)")
      Text "Plugins" (headline)
      Text (caption, secondary) "Drag effects here (from the mixer, the effects window or another column), or add them with a column's menu."
      Spacer
      Button "Add column" [split 1×2] ("A column: its effects one below the other")
      Button "Add row" [split 3×1] ("A row: its effects side by side, as high as the space above the mixer")
      OverviewViewsMenu "Views" [stack]
      OverviewWindowsMenu "Windows"
      Toggle(button) "Mixer" [vertical sliders] ("Show the mixer in the lower half")
    [no columns] "No columns yet." / "Add a column or a row above, then drag effects into it – from the effects window, the mixer or a rack."
    Scroll(h): columns side by side, rows across the full width; widths resizable (ResizeBar between them: "Drag to change the column's width; double-click to fit its effects")
  ResizeBar(vertical) "Drag to change the mixer's height; double-click for its usual height"
  [mixer shown] InputMixerView (embedded)
```

## Column / row (`OverviewColumnView`)
Head row: drag handle (moves the column: "A column: its effects one below the other – drag to put
it elsewhere" / "A row: …") · TextField title ("Column") · [rack column] OwnerLabel (the chain's
color and name) · Menu (column menu) · IconButton [+] ("Add an effect to this column") ·
IconButton [trash] ("Remove the column (the effects stay in their chains)").
Column menu: submenu "Show a rack" (every output pair "Outputs 1/2", — sources, — mixes: the
column then shows that chain live) · "Move left/up" · "Move right/down" · — · ✓ "Full width" ·
✓ "Tall plugins side by side" · — · [rack] "Open in a window of its own" · "Single plugins
instead of the rack" · — · the chains' effects to dock ("No effects in the chains yet"; ✓ for
docked ones).
Content: Scroll(v) for a column (effects one below the other), Scroll(h) for a row (side by side,
each with a resize bar: "Drag to change the effect's width; double-click for its share of the
row", a % guide while dragging). Drop target for effects ("Drop effects here" when empty).

## OverviewPlugin (one docked effect)
Header row: [docked from elsewhere] OwnerLabel ("Belongs to Outputs 1/2", in the chain's color) ·
EffectPowerButton · name · [AU elsewhere] "Show interface here" (compact) · Toggle [gauge]
("Input/output gain and level meters beside this effect") · IconButton [window] ("Open the
effect's own window") · IconButton [sliders] ("Edit it in the effects window") · IconButton
[x circle] ("Take it out of the column (it stays in its chain)") · [AU] Menu interface mode
(Interface / Controls / Interface and controls: "Show its interface, its controls, or both").
Context menu: Move to ▸ / Duplicate to ▸. Body: EQ curve / JSFX graphics / AU interface (others:
only the header), with side strips when gain staging is on.

## Menus
- **Views** ("Save the columns, rows and mixer as a view, or show a saved one"): built-in "All
  mixes", "All outputs", "All outputs as rows", "All mixes as rows", submenu "Single Channel
  Strip" (outputs, — sources, — mixes) · — · saved views ("No saved views yet") · — · "Save current
  view…" (alert "Save view", field "Name", "The columns and rows with their effects and racks, and
  the mixer half.", Save/Cancel) · "Replace" ▸ · "Delete" ▸.
- **Windows** ("Open the effects window, the rack, the mixer, the routing matrix, the audio graph,
  the rules or the settings"): "Effects window", "Input mixer", —, "Routing matrix", "Audio
  graph", "Rules for applications", —, "Settings…" (the overlay hides first).
