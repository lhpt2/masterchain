# Plugin windows and single views

## Plugin window (one per effect with an interface: EQ curve, JSFX graphics, Audio Unit)
Opened by "Open in window", a click on an effect's name, the window icon. Title = the effect's
name ("ReEQ – 1/2" style: `pluginWindowTitle`). Size = the plugin's own size plus the gain
staging strips; position, size, placement remembered per effect (and optionally saved with
chains/scenes). The window is tinted in its chain's color (color coding on).

```
Title bar (right side, accessory row of small icon toggles):
  [resizable plugins] Toggle "reflow" ("Plugin follows the window size (for plugins with resizable interfaces). Off: resizing the window zooms the plugin, and the other views keep its own size.")
  Toggle [gauge] gain staging ("Show gain staging: input/output gain, meters and Match, left and right of the plugin")
  Toggle minimal title bar ("Minimal title bar for this plugin's window (the window reaches under it; ⌘-drag moves the window)")
  IconButton reload (round arrow; "Reload the plugin (its settings stay) – after editing its file, or when its interface is drawn wrongly")
  IconButton folder ("Show the plugin's file in Finder"; the EQ: "Show the presets folder in Finder")
  [AU] Menu scaling ("How the plugin's interface is scaled (for plugins that draw wrongly when scaled)"): Picker "Interface scaling" (auto / scaled / own size …); for out-of-process plugins the note "Runs in a process of its own – shown at its own size (scaled, its buttons would miss)."; "Copy diagnostics"
  PlacementPicker: Window | Always on top | On desktop   (if "Placement controls in plugin windows" is on)
Content:
  Row
    [gain staging] GainStagingSideStrip(input) – 1/8 of the window or so
    Plugin interface (scaled to fit unless reflow; aspect kept)
    [gain staging] GainStagingSideStrip(output)
```
**GainStagingSideStrip**: "In"/"Out" label · Knob (gain, ±24 dB) · its value · a vertical
level meter with the dB value (or a CircularLevelMeter when lower than 110 pt) · input side:
LevelMatchButton "Out = In"; output side: WetKnob.

States: an AU without its own interface: "This Audio Unit has no user interface of its own. Its
settings are in the effects window."; interface shown elsewhere: live preview with "The
interface is shown in another place." + button "Show interface here" (a click anywhere on it
also claims it; notice "Preview – click to use the interface here"); out-of-process AU: an
orange (i) badge explaining it is shown at its own size.

Minimal title bars (global setting or per plugin): no title, transparent title bar, content
reaches under it; ⌘-drag anywhere moves the window; a drag grip appears on compact windows.
"On desktop" placement: the window sits on the desktop level like a widget (no shadow, below
other windows, on all spaces).

## Single view (rack) of a chain
A window per chain (output pair, mix, source) showing all its effects' interfaces – a column
(one below the other) or a row (side by side). Title "View – 1/2" / "View – <source>".
```
Title bar accessory:
  Picker(segmented) "Layout": Column [split 1×2] ("Column: the effects one below the other") | Row [split 3×1] ("Row: the effects side by side")
  Toggle gain staging · IconButton [sliders] ("Effects window") · PlacementPicker
Content: the chain as an overview column (see overview.md, `SingleChainView`): every effect with its header row and interface; effects can be dropped in (they move to this chain)
```
Its window frame and layout can be saved with the chain ("Save and restore the chain's single
view").

## EQ window
The 10-band EQ in a window: EQCurveView filling it; with gain staging: side strips; band
controls (EQBandControls, compact) on request.
