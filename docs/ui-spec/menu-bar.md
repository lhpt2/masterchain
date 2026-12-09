# Menu bar panel

The app's main surface: a status item in the menu bar that opens a **panel** (a window-style
menu, not a plain menu) of fixed width **470 pt** (padding 14, content 442), height = content.

## Status icon (priority order)
1. *exclamation octagon* (`exclamationmark.octagon.fill`) – an output is safety-muted
2. *warning triangle* – there is an error message
3. *waveform with exclamation* – a clip lamp is lit somewhere
4. *hourglass* – audio is starting
5. *speaker, filled* – running; *speaker outline* – stopped

## Before launch is done (`!launched`)
```
Column(spacing 12)
  Row: Text "MasterChain" (headline) · Spacer · Spinner(small)
  Text "Waiting for Core Audio (the audio system of macOS) – right after login this can take a moment." (callout, secondary, wraps)
  Divider
  Row: Spacer · Button "Quit"
```

## Normal panel
```
Column(spacing 12, leading)
  Row
    Text "MasterChain" (headline)
    Spacer
    [isStarting] Spinner(small) + Text "Starting…" (caption, secondary)
    Toggle(switch) ⇐ isRunning || isStarting  ⇒ on: start() / off: stop()
  HealthStatusLine          (load, dropouts, latency – see components.md)
  ScenesMenu
  StereoMixCapturePicker  title "Redirect from"
  Toolbar (centred row of glass items, see below)
  Divider
  Row
    Text "Outputs: <n> channels"
    Text <interfaces of the combination joined " + ", placeholders left out> (secondary, 1 line, middle-truncated)
    Spacer
    Button(small) "Interfaces…" ⇒ showSettings()   (Audio category)
  [device selected]
    RoutingView            (outputs)
    VolumeKeysView
    Divider
    EffectsSummaryView     (effects)
  [systemOutputIsAggregate && capture = system output]
    Label(warning, orange, caption, ≤ 4 lines) "The system output is an aggregate device: MasterChain only gets silence from it, and the apps stay muted. Set the system output (System Settings → Sound) to your audio interface; choose the aggregate device in MasterChain only."
    [suggestion] Button(small) "Use “<name>” as system output" ⇒ useSuggestedSystemOutput()
  SafetyMuteBanner(compact)
  [errorMessage] MessageBanner(compact)
  [a clip lamp is lit]
    Row: *waveform with exclamation* (red) · Text "A meter reached 0 dBFS (its clip lamp in the mixer is lit)." (callout, wraps) · Spacer
         · Button(small) "Show" ⇒ showMixer() · Button(small) "Reset" ⇒ clear all clip lamps
  Divider
  Row
    Toggle(checkbox) "Launch at login" → launchAtLogin
    Button "Refresh devices" ⇒ refreshDevices()
    Spacer
    Button "About"
    Button "Quit" ⇒ stop(); quit
```

## Toolbar
A centred row (spacing 6, padding 8×7) of plain buttons, each 55×45 pt: an icon (21 pt,
medium, hierarchical) above a title (10 pt, medium, 1 line).

| Item | Icon | Action | Tip |
|------|------|--------|-----|
| Overview | *columns* (`rectangle.split.3x1`) | showOverview() | "Overview: columns of plugins with their graphics, the mixer below" |
| Effects | *sliders* (`slider.horizontal.3`) | showEffectsEditor() | "Effects window" |
| Mixer | *vertical sliders* (`slider.vertical.3`) | showMixer() | "Input mixer: mixes of applications and inputs, each with its own effect chain" |
| Racks | *columns* | opens the Racks popover | "Rack: the plugins of one chain in a window of their own – also usable as a desktop widget" |
| Graph | *graph* (`point.3.connected.trianglepath.dotted`) | showGraph() | "Audio graph: sources → mixes → outputs; drag to reroute" |
| Setup | *gear* (`gearshape`) | opens the Setup popover | "More: color coding by output pair, glass windows" |

**Racks popover** (padding 12, min width 230): heading "Outputs", then per output chain a row
button (*columns* icon · "Chain <number name>" · Spacer · *arrow up right*, secondary; light
rounded fill) ⇒ showRack(pair); Divider; heading "Mixes", per mix a row button (*sliders* · the
mix's chain label or name · *arrow up right*) ⇒ showMixRack(mix). Choosing closes the popover.

**Setup popover** (width 290, padding 14, toggles as switches, label left, switch right):
- heading "General": "Setup…" (*gear*) ⇒ showSettings() · "Rules/Defaults…" (*app badge*) ⇒ showRules()
- Divider, heading "Editing": "Undo" (*arrow uturn backward*, ⌘Z) · "Redo" (*arrow uturn forward*, ⇧⌘Z)
- Divider: "Color by output pair" → colorCodePairs · "Distinct colors automatically" →
  distinctColors (disabled while color coding is off) · "Glass windows" → glassWindows ·
  "Reduce graphics load" → reduceGraphics · "Minimal title bars" → minimalTitleBars

## ScenesMenu
A borderless menu whose label is "Scene: <name>" (✱ appended when modified) or "Scene: –".
Tip: "MasterChain scenes: the whole setup in one preset – load, save, choose one for launch".
- "Save scene…" (disabled without a device) ⇒ saveScene() (asks for a name and the parts)
- Section "Load": every scene; settings-only scenes as "<name> (settings only)" ⇒ loadScene
- Submenu "Load without audio restart" (full scenes only; tip "The scene without what would set
  audio up anew or restart MasterChain: another capture, outputs on other interfaces, the other
  settings") ⇒ loadScene(withoutRestart)
- Submenu "Load parts": every full scene as "<name>…" ⇒ loadSceneParts (choose parts)
- Submenu "Delete": every scene ⇒ deleteScene
- Submenu "At launch: <name|last state>" (tip "What this audio interface starts with: the last
  state, or a saved scene with everything (it takes precedence over the pairs' launch
  chains)"): ✓ "Last state", then every scene (✓ the chosen) ⇒ setStartupScene
- Toggle "Save and load window layout with scenes" (tip "Open FX, EQ and rack windows with
  their positions, sizes and placements")
- Toggle "Save and load display settings with scenes" (tip "Glass windows, minimal title bars,
  reduce graphics load, compact rack, gain staging, menu view")
- "Show scenes folder"

## StereoMixCapturePicker ("Redirect from")
Pop-up picker → `captureUID`: "System output (<name>)" (follows System Settings → Sound),
"All interfaces (every app, wherever it plays)", "– device not connected –" (only when the
chosen one is gone), divider, every output device by name.
Tip: "Where new applications come from: the apps playing to the system output (follows System
Settings → Sound), the apps on every interface, or those playing to one device – e.g.
BlackHole, so only they go through MasterChain".

## RoutingView (outputs)
```
Column(spacing 8)
  Row
    Text "Outputs" (subheadline, secondary)
    Spacer
    IconButton(label) "Matrix" [grid] ⇒ showRoutingMatrix()
        tip "The routing as a matrix: sources down, output channels across (swap left and right there too)"
    StereoLinkButton(small) → routingMatrixSinglePoints (shared with the matrix)
    Menu(borderless) "Everything else":
        "On all pairs (1/2, 3/4, …)" · "Only on 1/2" · "Mono (L+R) on all" · — · "Off all outputs"
        ⇒ apply(preset) on every mix that plays everything else
  MixHeader (once, see below)
  Card per output pair (first 3 pairs; all when "show all") – scroll area of 320 pt when > 12 channels
  [channels > 6] Button(borderless, caption) "Show all outputs (<n>)" / "Show fewer outputs" (chevron down/up)
```
**Column width for mixes**: the menu shows at most 6 mixes. Linked stereo pairs: each mix
gets a column whose width = available room / mix count, clamped to 48…96 pt. Unlinked: fixed
44 pt per mix (two 22 pt cells, L and R side). The room is
`442 − card leading (6, +10 with color bar) − 6 − label 44 − (volume beside ? 158 : 0)`;
the volume goes beside the matrix while all columns fit at their smallest width (48 pt, unlinked 44 pt), else below it.

**MixHeader**: Row: empty space (card leading + 44), then per mix a column: dot in the mix's
color + tray icon if new applications arrive there; the mix name (`caption`, medium weight,
up to 2 lines, centred, scales down to 85 %, tooltip = full name); with unlinked stereo pairs
below it "L" "R". After them, if there are more than 6 mixes: link button
"+<n> mixes: matrix…" ⇒ showRoutingMatrix().

**Pair card** (rounded, light fill; off pairs dimmer and 65 % opacity). Tooltip: "<pair name> ·
<summary>" where summary = "In 3/In 4 + Music + Games · 2 FX" or "Off".
```
Row
  [color coding] PairColorBar (4 pt)
  Column
    [the pair has a name] Text "<name>" (subheadline semibold; the numbers stand right below it)
    Row
      Linked: Text "1/2" (callout semibold, width 44) + per mix a MatrixCell (26×16 inside a column-wide hit area, height 22):
              on = mix plays on the pair; "⇄" inside when swapped; click toggles (on → straight routing)
              tip "<Mix> plays on 1/2 – click: off" / "Play <Mix> on 1/2"
      Unlinked: OutputMatrix(transposed, header hidden, cell 22 pt): a row per channel ("L 1", "R 2"), per mix two cells (L, R side)
      [volume beside] Spacer · PairVolumeControls (min 150)
    [volume not beside] PairVolumeControls
```

## PairVolumeControls
Row: mute IconButton (*speaker*/*speaker slash*, red when muted; tip "Mute"/"Unmute") ·
Slider 0–1 (small; disabled while muted; moving it unmutes) · Text "73%" (caption, 34 pt,
right-aligned) · [volume keys enabled] Toggle(button) *keyboard* → followsVolumeKeys (tip
"Control this pair with the volume keys").

## VolumeKeysView
Toggle(checkbox) "Control with volume keys" → volumeKeysEnabled. If the permission is
missing: Text(orange, caption) "MasterChain needs the Accessibility permission to use the
volume keys." + Button(small) "Open Accessibility settings".

## EffectsSummaryView (effects)
```
Column(spacing 6)
  Stack (header)
    Picker(segmented, icons, small, centred) → menuEffectsMode for all outputs (clears the per-output views):
        Compact [text lines] | List [bullets] | One plugin [stacked rects]
        tip "Compact summary, list of all effects, or one plugin at a time"
    Row: Text "Effects" (subheadline, secondary) · Spacer · OutputsFilterMenu
  Per shown output pair (first 3, or all with "Show all outputs"; minus those hidden) – pair header, then its content
  [post-fader chains shown and not empty]
    Text "Post-fader" (subheadline, secondary)
    per post-fader chain: pair header, content
```
**OutputsFilterMenu** (borderless, icon *filter circle*, filled while something is hidden;
tip "Which outputs' effects the menu shows"): Section "Pre-fader": a toggle per output
("<number name>") · Section "Post-fader": the same for the post-fader chains · [something
hidden] Divider, "Show All". Hidden chains are stored as a list of pair numbers (post-fader
ones prefixed "p").

**Pair header** (Row, spacing 6):
ChainBypassToggle (*power*: green on, red bypassed, grey and disabled when empty; tips "Click to
bypass all effects of this pair." / "Effects of this pair are bypassed. Click to turn them on.")
· PairColorDot · Button(row, plain) ⇒ showEffectsEditor(pair): Text "<number name>" (monospaced
digits, ≤ 140 pt, truncated, tip = the full label) + chain title (1 line, struck through when
bypassed, secondary when empty/bypassed, tip = chain summary) + Spacer + *chevron right*
(tertiary) · Picker(segmented, icons, small) → this output's own view (tip "How the menu shows
these effects: compact, as a list, or one plugin at a time").

**Content**, only if the chain is on and not empty, by the output's view:
- Compact: nothing more
- List (MenuEffectList): per effect a row: EffectPowerButton · "1." · name · EffectOpenButtons ([window] "Open the effect's own window", [sliders] "Show this effect in the effects window")
- One plugin (MenuSinglePlugin): ‹ (prev) · "2/5" · › (next) · power · name · its graphics/EQ curve below
