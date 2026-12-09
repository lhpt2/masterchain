# Effects window

Title "Effects"; first size 960 × 680, minimum 860 × 560; tinted (title bar) in the shown chain's
color when color coding is on. Like REAPER's FX window: the chain on the left, the selected
effect on the right. Opened from the menu bar, strips (sliders icon), graph/overview
(double-click / "Effects…"), with a chain and optionally an effect preselected.

```
Column(spacing 14, padding 16)
  [no device] "Select an output device first."
  Heading row
  Row(top)
    Sidebar (260 wide, full height)
    Divider
    Detail: Scroll(v), padding leading 16; width = available − scroll bar reserve (so a scroll bar never shrinks the graphics)
```

## Heading row – whose chain it is
```
Row(center, spacing 12)
  Icon 26 pt (secondary): app icon / mic / device icon for a mixer source; *stack* for a mix; *speaker* for an output pair
  Column
    Text (caption, secondary) – what it belongs to:
       "Effect chain of an output pair · Outputs 1/2"
       "Effect chain of a mix (on the sum of its sources, before its pan and fader)"
       "Effect chain of a mixer source · in Music, Games"
       "Effect chain of everything else (what plays in no mix of its own)"
    Row: PairColorDot · Text (title3, semibold, 1 line) – the name: pair title ("Monitor L/R" / "Outputs 1/2"), mix name, source name
  Spacer
  ChainLatency ("2.0 ms")
  AutoGainToggle
  Picker(segmented) – quick access to the output pairs ("1/2", "3/4"; tooltip = pair title; none selected while a mix/source chain is shown); ≈ 64 pt per pair
  Menu "Mixes & sources" [stack]  tip "Show a mix's effect chain or a mixer source's"
     Section "Mixes (on the sum of their sources)": every mix (✓ current)
     Section "Mixer sources": every source (not Everything else) (✓ current)
     — "Everything else" (tooltip: the Everything-else explanation)
```

**AutoGainToggle**: Toggle "Auto gain" (tip "Keeps the chain's output as loud as its input, so
effects don't change the overall level") + the current correction "+1.3 dB" / "±0.0 dB".

## Sidebar – the chain
```
Column(spacing 8)
  Row: ChainBypassToggle · "Chain" (subheadline, secondary) or "Chain – bypassed" (red, semibold) · Spacer
       · Toggle(button) [gauge] → showGainStaging ("Show input/output gain and level meters for each effect")
       · ChainsMenu (see components.md)
  Scroll(v) list (fills the height):
     [empty] "No effects in this chain yet." / "Add one with ＋ (the plugin browser), or drag one here from another chain." (secondary, centred)
     Slot row per effect (own height):
        Row: EffectPowerButton · type icon (warning triangle if failed, vertical sliders for the EQ, puzzle piece for plugins) · name · Spacer · [gain staging on, not bypassed] compact EffectMeters
        selected: accent background; click selects; draggable (effect payload); a drop puts the effect before it
        context menu: "Move up" · "Move down" · Move to ▸ · Duplicate to ▸ · — · "Replace…" (browser) / Minimal edition: "Replace with 10-band EQ" · — · "Remove from chain"
     [not empty, not full] Button "Add an effect (or double-click here)" [+ circle] (accent tint on light accent background)
     Empty area below: double-click = add; context menu = add menu ("Add effect…", "Add 10-band EQ"); drop = at the end; tip "Double-click the empty space to add an effect"
  Text (caption, secondary) "Signal flow: routing → effects (top to bottom) → volume"
  Divider
  Row (toolbar): Button "Add" [+] ("Add effect") · IconButton [−] ("Remove from chain") · IconButton [chevron up] ("Move up") · IconButton [chevron down] ("Move down")
```

## Detail – the selected effect
[gain staging on] **GainStagingStrip** on top, then a divider:
Row: Knob "In" (±24 dB, 0.5 steps; value below; tip "Gain in dB. Drag up or down or scroll (⌥:
fine), double-click for 0 dB.") · **LevelMatchButton** "Out = In" (sets Out once so the effect
is as loud as its input, measured over the last seconds; shows the change "+2.5 dB", a check
mark when matched, "no signal"; tooltip explains the difference to Auto gain) · EffectMeters ·
**WetKnob** "Dry/Wet" 0–100 % (double-click 100 %) · Knob "Out".

Then by effect type. Every effect's header has the same parts, in this order: name ·
Spacer · ABButton · presets menu · **mode tabs** · "Open in window" · **reload** · **folder**.

- **Mode tabs** (`PluginDetailModePicker`): Picker(segmented) "Interface" | "Controls" | "Both"
  → `effectsDetailMode` – **one choice for every plugin** in the effects window, remembered.
  Interface = the plugin's own interface (EQ: its curve; JSFX: its graphics; AU: its view);
  Controls = its controls (EQ: the bands; JSFX: the sliders; AU: the parameter sliders);
  Both = the interface above (60 % of the height it would get alone), the controls below under a
  heading "Controls" with a chevron that folds them away (tip "Fold the controls away – more room
  for the interface" / "Show the controls"); folded, the interface takes the full height. The
  folded state is one setting for every plugin (`effectsControlsCollapsed`).
  Tip "The plugin's own interface, its controls, or both (the interface above, the controls
  below)". Shown only when the effect has both (a JSFX plugin without graphics or without
  sliders shows what it has, without tabs).
- **Reload** (`PluginReloadButton`): round arrow icon, as in the plugin windows ⇒ reloadPlugin
  (its state kept; a JSFX file is read again – also when it failed to load). Tip "Reload the
  plugin (its settings stay) – after editing its file, or when its interface is drawn
  wrongly". Not for the built-in EQ.
- **Folder** (`PluginRevealButton`): folder icon ⇒ revealPlugin: a JSFX plugin's file, an Audio
  Unit's bundle (.component or the app of an AUv3; not found: the AU folder) selected in the file
  manager; the EQ: its presets folder. Tip "Show the plugin's file in Finder" / "Show the
  presets folder in Finder".

- **10-band EQ**: header "10-band EQ" (headline) · ABButton · EQ presets menu · mode tabs ·
  "Open in window" ("Show the EQ curve in its own window, with gain staging and band controls
  on request") · folder. Then **EQProfileEditor** by mode: EQCurveView (height 110, resizable
  60–600 by a grip below it, double-click resets) and/or **EQBandControls**: 10 columns (31 Hz … 16 kHz): value
  text (double-click resets), VerticalSlider ±12 dB, frequency label, Q Knob (logarithmic) with
  "Q 1.41"; below: "Preamp" Slider with its dB value and a "Reset" button.
  **EQCurveView**: 20 Hz–20 kHz log scale, ±12 dB, grid lines at 0/±6 dB and at the band
  frequencies, the response curve (from the engine).
- **JSFX plugin**: header: plugin name (headline) + author (secondary) (or the file name) ·
  ABButton · JSFX presets menu · mode tabs (graphics and sliders) · "Open in window" ("Show the
  plugin's own user interface in a separate, resizable window") · reload · folder; below it the
  path (caption, selectable). Another plugin is chosen with "Replace…" (plugin browser), not
  here. Interface: its graphics, scaled to the detail's size. Controls: one row per visible
  slider: name (tip: name) · a Picker for choice sliders, else a
  Slider (min…max, step) with its value text; "Reset to defaults". None: "This plugin has no
  adjustable sliders." Load error: "The plugin could not be loaded. Audio passes through
  unchanged." + the error text (monospaced, scrollable).
  Editions without JSFX: "JSFX plugins aren't part of this version of MasterChain; audio passes
  through this effect unchanged."
- **Audio Unit** (`AUEditor`): name (headline) · manufacturer (secondary) · ABButton · AU presets
  menu · scaling menu · mode tabs (choosing Interface or Both brings its interface here) · "Open
  in window" · reload · folder. Interface panel: the AU's view (or a live
  preview with "The interface is shown in another place." + "Show interface here" when it is
  open elsewhere – an AU has one interface; a click brings it here). Controls: per parameter
  name · Slider · value ("This Audio Unit has no adjustable parameters here. Use its window.").
  States: "Loading…" (spinner), load error (warning + "Audio passes through unchanged."),
  render error ("The Audio Unit reports an error while processing (<status>); audio passes
  through unchanged."). Editions without AU: "“<name>” is an Audio Unit – they are part of the
  Full version of MasterChain; audio passes through this effect unchanged."
- Nothing selected: "Select an effect to edit it."

## Plugin browser (sheet)
Opened by "add" (any +, double-click on empty space) or "Replace…". Size ≈ 760 × 520.
```
Column
  Row: Text "Add effect" | "Replace effect" (headline) · [scanning] spinner · IconButton [reload] ("Look for plugins again (JSFX folders, Audio Units – e.g. after installing one)")
  TextField "Search by name, manufacturer, folder or tag"
  Row
    Sidebar list (categories, with counts):
      [star] "Favorites (n)" · "All plugins" · "Built-in"
      Section "JS": "All JS (n)" · tags ("Analysis (n)", …) · "Without tags (n)" · folders [folder] ("Top level (n)", …)
      Section "AU": "All AU (n)" · per manufacturer "(n)"
    Table (single selection; double-click = choose): format badge ("JS", "AU", "Built-in") · name · star toggle ("Add to favorites"/"Remove from favorites") · detail (author / manufacturer / folder, secondary)
      context menu: "Add to favorites"/"Remove from favorites"
  Text "<n> plugins" (caption)
  Filters: Toggle "Hide Apple's Audio Units" ("Hides the Audio Units that come with macOS (AUDelay, AUReverb, …)") · Toggle "Hide plugins that need graphics" ("Plugins with their own graphics but no sliders can't be operated in this version of MasterChain.") · Toggle "Only audio effects" ("Hides plugins that don't process the incoming audio: MIDI tools, synths, samplers and generators.")
  JSFX folders: per folder [folder | missing folder] path (tip: path) · "not found" (orange) · IconButton [minus circle] ("Remove from search folders"); "Add folder…" · "Add REAPER folder"
  Row: "Other JSFX file…" · "Show AU folder" ("Opens ~/Library/Audio/Plug-Ins/Components – put AUv2 plugins (.component) there (more folders: Settings → Effects). AUv3 plugins come with their app.") · Spacer · "Cancel" (Esc) · "Add" | "Choose" (Return, default)
```
Built-in = the 10-band EQ. The Minimal edition has no browser: + adds an EQ directly.
