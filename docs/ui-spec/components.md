# Components

Reusable widgets. Each is specified by look, behaviour, bindings and accessibility. Values in
dB use one decimal ("+1.5 dB", "−∞" below the range); percentages are whole numbers.

## Basic controls

| Type | Description |
|------|-------------|
| `Button` | Text button. `role: destructive` = red text in menus. |
| `IconButton` | Borderless icon button, `caption2`–`caption` size, always with a tooltip and an accessibility label. |
| `Toggle` | Checkbox in forms/menus; `Toggle(button)` = a small push button that stays pressed (e.g. "Ø", "Mono", the keyboard icon). |
| `Picker(segmented)` | Segmented control; `Picker(menu)` = pop-up button. |
| `Menu` | Pull-down menu; items may be checked (✓), disabled, grouped in titled sections, nested. "Borderless" menus look like plain text with a small arrow. |
| `TextField` | One line; inline rename fields commit on Return or when focus leaves. |
| `ContextMenu` | Right-click menu on any element. |
| `Popover` | Small floating panel anchored to a control (arrow below). |
| `Sheet` | Modal panel attached to a window. |

## InfoBadge `(i)`
Icon *info circle*. Shows its text in a popover **immediately on hover** (no tooltip delay) and
toggles it on click; popover width 300, padding 12, `callout` font. Accessibility: "Information".
Variant with a filled orange icon for warnings ("runs in a process of its own").

## Tooltips
All tooltips appear after 300 ms (shorter than the system default).

## Fader (`VerticalFader`)
Vertical fader for a level in dB with a **scale** to its left.

- Range: sources and mixes −60 … +12 dB; outputs −60 … +1 dB (dB = 40·log10(volume 0–1);
  the level stops at 0 dB, the +1 leaves room on the meters above 0 dB). Where the interface has
  a level of its own for that channel, an output fader sets it (setting: always MasterChain's).
- Travel mapping: `position = ((10^(dB/20) / top)^(1/4) − bottom) / (1 − bottom)` with
  `top = 10^(max/20)`, `bottom = (10^(min/20)/top)^(1/4)` – fourth-root curve, like a desk.
  Bottom of the travel = −∞ (off).
- Scale marks: +12, +6, 0, −6, −12, −24, −40 (those inside the range) and "−∞" at the bottom;
  a tick and the number per mark, aligned to the cap's centre for that value.
- Cap: a "retro" fader cap (dark body, a coloured accent line – the mix's/pair's color, red by
  default; with glass windows a translucent white-tinted cap).
- Drag on the cap: moves it 1:1 with the mouse. **⌥ or ⇧ held: 10× finer** (switching the
  modifier mid-drag re-anchors without a jump). Without fine mode, within ±1.2 % of the travel
  around 0 dB the cap snaps to 0 dB (detent).
- Click on the track (not the cap): jumps there. Double-click: 0 dB.
- While dragging, a small label above the cap: "−3.0 dB  Δ +2.5 dB" (value and change).
- Scroll wheel / two fingers: changes the value (up = more; ⌥ fine).
- Tooltip: "<value> dB – <help> ⌥ or ⇧ while dragging: fine."
- Accessibility: adjustable; label = whose level ("Music"), value "+1.5 dB" or "Off".

## Knob
Small rotary control (default ~22–28 pt).
- Look: circle, value arc over 270° starting bottom left, a pointer line.
- Drag up/down changes the value (≈ 150 pt for the whole range; ⌥ finer); optional
  logarithmic mapping (equal drag = equal ratio, used for Q).
- Scroll wheel: up = more (⌥: 5× finer). Double-click: default value.
- Accessibility: adjustable in 5 % steps; label (e.g. "Input gain"), value with unit.
- Used: source input gain (−24 … +24 dB), effect input/output gain (±24 dB, 0.5 dB steps),
  dry/wet (0–100 %, default 100), EQ band Q.

## VerticalSlider
Native vertical slider (EQ bands: ±12 dB, ticks), optional tick marks.

## PanControl
Horizontal balance/pan bar (−1 … +1): drag to set; **double-click or middle-click: centre**.
Text inside: "C", "L 30", "R 15". Tooltip "Balance (double-click or middle-click: middle)"
(stereo sources/mixes) or "Pan (…)". Accessibility: "Balance, <name>", value = the text.

## Mute / Solo buttons
Square buttons "M" / "S". Mute on: filled red/orange; solo on: filled yellow. Tooltips "Mute" /
"Muted – click to hear it"; solo's tooltip is given by the strip ("Solo in this mix: it plays
only its soloed sources", "Solo: only the soloed mixes play").

## Power buttons
- `EffectPowerButton`: icon *power*, 16 pt; green when on, grey when bypassed. Tooltip
  "Click to bypass this effect." / "This effect is bypassed. Click to turn it on."
- `ChainBypassToggle`: same look for a whole chain; "Click to bypass all effects of this
  pair." / "Effects of this pair are bypassed. Click to turn them on."

## Meters
- **VerticalLevelMeter**: in the strips the meters stand beside their fader **on the fader's dB
  scale** (same curve, a value is where the cap would be for it) and go on above the fader's top
  to their own top (a few dB); elsewhere: capsule, scale −60 … +6 dBFS (`position = (dB+60)/66`), gradient
  green → yellow (−6) → red (≥ 0). With an RMS value: the RMS as the solid bar, the peak
  lighter above it. **Peak hold** line (2 pt): holds 1.5 s, then falls (×10^−t); red when it
  reached 0 dBFS. Widths 5–6 pt; L and R side by side.
- **LevelMeterBar**: the same horizontally (effect in/out), height 4–6 pt.
- **CircularLevelMeter**: a ring from bottom left to bottom right with the value in the middle
  (for low heights of the gain staging strips).
- **LoudnessMeter**: thin vertical bar of the short-term loudness (3 s) with the momentary
  (400 ms) as a line; tooltip "Loudness (EBU R 128): short-term (3 s) −18.0 LUFS, momentary
  (400 ms) −16.2 LUFS". Shown when "Show the loudness (LUFS)" is on.
- **LevelAndLoudness**: under a fader: its dB value, below it "−18 LUFS" (if loudness shown).
- **PeakReadout** (clip lamp): capsule with the highest peak since the last click in dBFS
  ("−3.2", "–" for nothing); **red with white text once 0 dBFS was reached, stays lit until
  clicked** (click resets). The menu bar icon shows a clip while any lamp is lit.
- **EffectMeters**: "In" and "Out" `LevelMeterBar`s with their dB values (30 Hz).

## HealthStatusLine
Shown while audio runs (caption, 1 line, spacing 10): *cpu* "37 %" – load of the audio thread
(its longest cycle in the last second as a share of the time a cycle has; orange ≥ 70 %, red ≥
90 %; tip explains, "Near 100 % it drops out – take a larger buffer (Settings → Audio →
Real-time) or fewer plugins.") · Button *check circle* / *warning triangle* (orange) "Dropouts:
3" (compact: "3"; click counts from zero; tip "Dropouts since audio was set up: cycles that came
too late (crackles, gaps). Click to count from zero. Last: <time>.") · "256 @ 48 kHz (5.3 ms)"
(secondary; tip: the latency to each output, "1/2: ≈ 11.4 ms"). Refresh ≈ 1 s.
**OutputLatencyText**: "≈ 11.4 ms" (caption2, secondary) under an output strip; tip with its parts.

## LimiterMenu (per output)
Borderless menu labelled "Lim" (secondary, off) or "Lim -0.3" (orange): "Off", —, ceilings
0.0 · −0.1 · −0.3 · −1.0 · −3.0 · −6.0 · −12.0 dBFS (✓ the current). Tip "Brickwall limiter: no
sample goes over −0.3 dBFS (after the volume)" / "Brickwall limiter after the volume: off".

## Recall Safe
`RecallSafeToggle`: a menu item "Recall Safe" (✓ when on; tip "Loading a scene leaves this as it
is") in the context menus of mixes and outputs. `RecallSafeBadge`: a small *lock* on the strip
while on (tip "Recall Safe: loading a scene leaves this as it is").

## MIDI Learn
Every fader, mute button and pan control has, in its context menu: "MIDI Learn" (or "MIDI Learn
(another control)" when one is assigned) · [assigned] "MIDI: <controls>" (disabled) · "Forget MIDI
Control" · [learning] "Cancel MIDI Learn". While learning, the control is outlined in the accent
color with the tip "Move a MIDI control to assign it (right-click to cancel)".

## MatrixCell
Square cell (20–24 pt) with a light background; **on** = a rounded square filled with the
row/column color (accent color if none), **off** = an outlined empty square. A vertical line
at the start of each pair group. Blocked = 40 % opacity, not clickable. Every cell has a tooltip
saying what a click does ("Into Music", "In Music – click: out").

## StereoLinkButton
Icon *link* (closed = stereo pairs linked, broken with a slash = unlinked) with the text "Link
stereo pairs"/"Unlink stereo pairs". Linked: a click in an output matrix sets L and R of a pair
together (straight or swapped); unlinked: single points. Shared setting.

## PairColorDot
Small filled circle in the entity's color; click opens a popover: "Color by output pair"
toggle, "Distinct colors automatically", eight color swatches (with names), a custom color, reset.

## ABButton
Text button "A/B" – the shown one bold. Switches between two settings of an effect (changes go
to the one shown; B starts as a copy of A). Tooltip explains it; accessibility "Compare A/B".

## Banners
- **MessageBanner**: red *warning triangle* + text, closable (× icon, "Close the message").
  Compact (in the menu): at most 3 lines, "More"/"Less" link for longer texts (> 160 chars),
  full text as tooltip, selectable. Full width, never widens its container.
- **SafetyMuteBanner**: shown while any output is safety-muted. Red octagon icon, light red
  rounded background. Full: "Outputs 1/2 muted for safety: the level went over +6 dBFS
  (feedback? a plugin?). Find the cause, then let them play again." + button "Let play again".
  Compact (menu): "Outputs 1/2 muted for safety (over +6 dBFS)." (2 lines max), button below,
  full text as tooltip.

## Strip parts (mixer)
- **StripHeader**: large icon (28 pt) above the name (bold, 1–2 lines, centred).
- **Strip frame**: rounded rectangle, light fill; width per strip, changeable by dragging its
  right edge (`StripWidthHandle`: double-click = usual width; context menu "Reset width",
  "Reset all strip widths").
- **FaderHeightHandle**: thin grip between a strip's upper part (effects) and its fader part;
  dragging changes the **fader share of all strips** (default 60 %); double-click or context
  menu "Reset fader height". Hidden when strips are too low (then the FX list is hidden too,
  only the FX bar stays).
- **StripFXList**: see mixer-window.md.

## Menus used in several places
- **ChainsMenu** (saved chains of a chain): "Save chain…", section "Load (replaces the
  chain)", submenu "Append to the chain", submenu "Delete"; submenu "At launch: <name>"
  (✓ "Restore last state" or a saved chain "Load a saved chain with all its settings");
  toggles "Save FX window positions with the chain", "Restore FX window positions when
  loading", "Save and restore the chain's single view (window, layout)"; "Show chains folder".
  Label "Chains" (compact: an icon *stack*). Tip: "Save or load effect chains".
- **Save dialogs** for a chain or a preset propose the name of the chain/preset last loaded
  there (else the chain's summary / empty).
- **Presets menus** (EQ / JSFX / AU / CLAP): sections "Your presets", "Factory presets"; "Save
  preset…", submenu "Delete preset", "Reset to defaults" (JSFX) / "Reset all Q values" (EQ),
  "Show presets folder"; JSFX also "Import preset library…" / "Export preset library…" (REAPER
  `.rpl`). Presets are REAPER's preset files in REAPER-like folders. Label "Presets" (compact:
  icon). Empty: "No presets yet".
- **EffectTransferMenus**: "Move to" / "Duplicate to" → every chain (outputs, sources, mixes).
- **PlacementPicker**: segmented symbols for a window's placement: normal window / always on
  top / on the desktop (widget). Tooltip per symbol.

## ResizeBar / ResizeGuide
Thin bar between two areas; drag to resize, the cursor shows the direction; a guide line with
"42 %" while dragging; double-click = usual size.

## Rename
- `RenameOnDoubleClick`: a name that turns into a text field on double-click (tooltip "Double-
  click to rename").
- Rename dialog: modal alert with a title ("Rename “Music”"), optional info text, one text
  field (selected), buttons "Rename" (default) and "Cancel".

## Drag and drop (payloads)
Text payloads, so any framework can carry them:

| Payload | Dragged from | Dropped on |
|---------|--------------|------------|
| `masterchain-effect:<chain>:<slotID>` | an effect's entry (lists, strips, columns) | an effect (before it), a chain's empty area (at the end), a column. ⌘ held: duplicate |
| mixer source (mix + source id) | a source strip's head | a mix (moves it there; ⌘: also there) |
| `masterchain-mix:<id>` (mixer) | a mix strip's icon | another mix (put before it) |
| `masterchain-graph-source:<key>` / `-mix:<id>` / `-pair:<n>` | graph nodes | graph nodes (connect; already connected: disconnect) |
| `overview-column:<id>` | a column's head | another column (put before it) |
