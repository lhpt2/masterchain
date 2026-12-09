# Mixer window

One window with five tabs. **Titled after its tab** ("Mixer", "Matrix", "Effects", "Graph",
"Rules"); first size 900 × 520; size and position remembered. Smallest size per tab: Mixer 560 ×
500, Matrix 470 × 360, Effects 760 × 460, Graph 480 × 360, Rules 680 × 330.
Opened from: the menu bar (Mixer → Mixer tab; "Matrix" → Matrix tab; Graph → Graph;
"Rules/Defaults…" → Rules), the overview, settings. **Each opener selects its own tab.**
On opening or switching tabs the window is fitted once to what the tab needs – larger (as far
as the screen allows) or smaller (never below its minimum size): the Mixer tab in width (all
strips), the Matrix tab in both directions (the matrices), the Graph tab to the graph at 100 %;
the Rules tab keeps the size. Later the window keeps the size the user gives it. Contents
narrower or lower than the window are **centered** horizontally, from the top (strips,
matrices; the graph centered both ways). The matrix section is as wide as its widest matrix
(at least 420 pt); its explanatory texts wrap to that width.

```
Column
  Picker(segmented, icon+text, centred, padding 8) → mixerTab:
      Mixer [vertical sliders] | Matrix [grid] | Effects [sliders] | Graph [graph] | Rules [list]
      tip "The mixer, the routing as a matrix, the effects, the routing as a graph, the rules and defaults"
  Divider
  <tab content>
```

## Tab "Mixer" (`InputMixerView`)
Minimum 520 × 440 (embedded in the overview: none, padding 8).
```
Column(spacing 10, padding 14)
  SafetyMuteBanner
  [errorMessage] MessageBanner
  Row (top bar; never wraps – texts shorten)
    Button "New mix" [+] ⇒ addMix()   (disabled at 16)
    Menu(borderless) "MasterChain devices: 3 of 4" [speaker+tv], orange when not all exist
        tip "Audio devices other applications and browser tabs can play to (MasterChain Tab 1–4, and the ones you add)"
        per device "Rename “<name>”…" (rename dialog: "Applications and browser tabs see the device under this name. Empty: its default name.")
        "No MasterChain devices yet" (when none) · —
        "Add a MasterChain device" (disabled at max) · submenu "Remove" → "Remove “<name>”" (confirm: "Remove “<name>”?" / "Applications and browser tabs playing to it go back to their default output. Mixes keep its strip." / Remove · Cancel)
        — · "Make all MasterChain devices anew"
      [not all exist] Button(small) "Create"
      (refreshes every 2 s)
    [there are sources in no mix; checked every 2 s] Button(small) "Show unassigned sources" [dashed question square]
        ⇒ the Matrix tab with them marked; tip "The matrix, with the applications and MasterChain devices that are in no mix marked"
    [stopped] Label(orange) "MasterChain is stopped: the mixes play once it runs." [pause]
    Spacer
    InfoBadge: "Applications in a mix play only through it. What plays in no mix of its own (“Everything else”) plays in the mixes it is routed to (input matrix, a screen marks them). Applications that start playing without a rule arrive in the mixes chosen for them (a tray marks them; Settings → Mixer, rules, input matrix). A source's effect chain is shared by its mixes (it runs once), unless a mix gives it one of its own. The pin on a mix docks it on the left."
    Menu [ellipsis]  tip "More: idle MasterChain devices, the graph, rules for applications, REAPER export and import, audio processes (diagnosis)"
        Toggle "Show the outputs as strips" → mixerShowsOutputs
        Toggle "Show idle sources" ("Applications in a mix that play nothing now: shown, or their strips hidden until they play")
        Toggle "Show idle MasterChain devices"
        — "Hide all sources (mixes folded)" · "Show all sources"
        — "Graph…" · "Rules/Defaults…"
        — Submenu "REAPER": "Export as track template…" · "Export as project…" · — · "Import mixes from REAPER…"
        — "Audio processes…" (sheet)
  Strips area (fills the rest; strip heights follow it)
    Row(top, spacing 10)
      [docked mix] MixGroup (not scrolled, its natural width)
      Scroll(h)
        Row(spacing 14): MixGroup per mix (in order, without the docked one)
          [show outputs] double vertical line (2 × 2 pt, set apart) · OutputsGroup
```
Strip panel height = area height − 28; the fader part takes `mixerFaderShare` of it, the effects
part the rest. Below a minimum height the FX lists hide (the FX bar stays).

### MixGroup (one mix)
Rounded box (radius 8, light fill; highlighted with the accent color while something is dragged
over it). Accepts drops of sources (move here; ⌘: copy) and mixes (put before).
```
Row(top, spacing 4)
  [mix not folded]
  SourceStrip per source (without "Everything else"; idle MasterChain devices hidden unless shown; re-checked every 2 s)
  AddSourceStrip (64 pt wide; with an (i) while the mix is empty)
  MixStrip
```
A **folded** mix shows only its MixStrip (stored per mix in the layout).
Touching a strip (a click anywhere on it) makes the **Effects tab** show its chain.

### SourceStrip
Background tinted with the mix's color. Context menu on the whole strip.
```
Column(spacing 4)
  StripHeader: SourceIcon (app icon, mic, mic+meter for pairs, speaker+tv for devices, faded when the app isn't running) / name
      draggable (to another mix); tip = what it is ("com.apple.Music", "Input of the interface (mono)", "Whatever plays to this audio device", "<bundle> – not running", "Audio device – not there")
  SourceInputGain row – adapts to the width (first that fits):
      "Gain" · Spacer · "+5.1 dB" · Knob(−24…+24, default 0) · Toggle(button) "Ø" (polarity)
      without "Gain"; then without the value (it moves into the knob's tooltip)
      tip "Input gain before the effect chain (double-click the knob: 0 dB)"; Ø: "Invert the polarity (phase) of this source"
  SourceFXList = StripFXList + a chain-choice link icon before it:
      Menu [link | link+]  tip "Shared chain: the same effects in every mix this source is in (they run once)" / "A chain of its own (<mixes>)"
        section "Effect chain": the source's chains (✓ current) · "New chain for this mix"
  FaderHeightHandle (if lists shown)
  PanControl (balance for stereo sources)
  Row: Mute · Solo ("Solo in this mix: it plays only its soloed sources") · link toggle [link / link+] ("Fader linked: it moves with this source's linked faders in the other mixes (click: unlink)" / "Link the fader with this source's linked faders in the other mixes")
  FaderArea: Fader(−60…+12, accent = mix color) + SourceMeters (L/R after its chain × level/pan, 5 pt)
  DecibelText, tip = the gain stages ("input gain +3.0 · chain −1.2 · level −6.0 …")
Context menu: [MasterChain device] "Rename “<name>”…" — "Effects…" · "Single view…" · ChainChoice section · submenu "Also in mix" (other mixes) · — · "Remove from the mix" (destructive)
```

### StripFXList (sources, mixes, outputs)
```
Column(spacing 2)
  FX bar – adapts to the width (first that fits):
     ChainBypassToggle · "FX" · [chain link] · Spacer · latency "2.0 ms" (orange ≥ 20 ms; tip "The delay this chain's effects add (lookahead, linear phase …)") · IconButton [rack] · IconButton [sliders] · IconButton [+]
     without the latency
     … · Menu [ellipsis]: "Add an effect…" · "Effects window…" · "Single view…" · — · "Latency: 2.0 ms"
     rack tip per kind ("The source's effect chain in a window of its own (a column or a row)"), sliders tip ("…, in the effects window"), + "Add an effect (plugin browser)"
  [tall enough] Scroll(v), exactly the strip's width (scroll bar inside):
     per effect:
       Row (rounded, light fill): EffectPowerButton · name (callout, 1 line; strikethrough + grey when bypassed; click = open the effect; tip "Click to open, drag to move (⌘: duplicate)") · [has a view] IconButton eye/eye.slash ("Show/Hide the plugin view in this strip")
         context menu: "Open" · "Turn on"/"Bypass" · "Replace…" · "Reload plugin" · Move to ▸ · Duplicate to ▸ · "Remove" — "Show/Hide plugin view" · "Show all plugin views in this strip" · "Hide all plugin views in this strip"
         draggable (effect payload); a drop on it puts the dropped effect before it
       [view shown] mini view: EQ curve (36 pt) / JSFX graphics (60 pt) / AU interface (≤ 90 pt), as wide as the strip, cut at the right; dimmed + desaturated when bypassed
     empty: "No effects – double-click or ＋" (caption2, tertiary)
     the whole empty area: double-click = plugin browser; drop = at the end
```

### AddSourceStrip
64 pt wide, dashed rounded outline, full height; icon *plus circle* (title2) and "Add source"
(caption), secondary. Disabled at 32 sources. Tip "Add a running application or inputs of the
interface". While the mix is empty an `(i)` sits ~34 pt below the centre: for a mix that new
applications arrive in "Applications without a rule of their own arrive here when they play.
Click to add a source, or drag one here.", else "No sources yet. Click to add an application,
inputs or a MasterChain device – or drag one here from another mix."
Click opens a menu **at the mouse position**:
- header "Running applications": each running app with its icon (16 pt); "None" if none
- — header "Inputs of the interface (mono)": every input channel by name
- — header "Input pairs (stereo)": "Input 1 + Input 2", …
- — header "MasterChain devices (for browser tabs, apps' output settings)": every device;
  "Create MasterChain devices (4)" when some are missing
Items already in this mix are disabled. Inputs that would feed back (a loopback device's input
MasterChain also plays on) show "<name> – would feed back", disabled, tooltip "A loopback
device's input (BlackHole, a MasterChain device …) that MasterChain also plays on: it would feed
MasterChain back into itself."

### MixStrip
```
Column(spacing 4)
  StripHeader: icon *screen* when everything else plays here, else *vertical sliders* (draggable onto another mix: "Drag onto another mix to put it there") / PairColorDot + RecallSafeBadge + MixNameField (double-click to rename inline; empty = "Mix n")
  Row(spacing 3): CollapseToggle (*chevron left* / *chevron right*; tip "Hide the sources' strips: only the mix's own" / "Show the sources' strips (3)") · [new apps arrive] tray icon ("Applications that start playing without a rule arrive here") · [plays everything else] screen icon (tooltip: the Everything-else explanation) · DockToggle pin / pin.fill ("Dock on the mixer's left: it stays in view while the others scroll" / "Docked on the mixer's left (click: among the other mixes)") · PostFaderButton
  StripFXList of the mix's chain ("The mix's effect chain in a window of its own (a column or a row)", "The mix's effect chain (on the sum of its sources), in the Effects tab")
  FaderHeightHandle
  PanControl (balance)
  Row: Mute · Solo ("Solo: only the soloed mixes play") · a MuteGroupButton per mute group it is in (its short name; orange
       while the group is muted; click mutes/unmutes all its mixes; tip "Mute group “Band”: mutes all its mixes")
  FaderArea: Fader(−60…+12, "Volume of the mix (double-click: 0 dB)"; moves its linked faders along) + MixMeters (PeakReadout, L/R VerticalLevelMeter 6 pt with RMS, LoudnessMeter)
  LevelAndLoudness (tip = gain stages)
  Text "Outputs" (caption semibold, secondary) · OutputPairsMenu ("1/2, 3/4 Monitor" or "No outputs"; ✓ items = pair titles;
      Section "Into mixes (nested)": every other mix (✓; disabled where it would make a circle);
      tip "Output pairs the mix plays on – through their effect chains – and the mixes it plays into (nested, after its fader, before their chains)")
  (the footer is as high in every strip, so the faders line up)
Context menu: "Rename…" — "Effects…" · "Single view…" · "Post-fader effects…" — "Move left" · "Move right" —
  "New applications come here" (✓; last one disabled) · "Everything else plays here" (✓; last one disabled) —
  RecallSafeToggle · Submenu "Groups" (MixGroupsMenu) — "Delete the mix" (destructive; not the last mix)

**PostFaderButton** (borderless, caption2 semibold): "Post" or "Post 2" (the number of effects;
accent color while it has effects and is on) ⇒ the post-fader chain in the effects window. Tip
"Post-fader effects: after the volume, on what goes out (a meter, say)" (outputs using the
interface's own level: "… – they hear the level the interface plays at").

**MixGroupsMenu** ("Groups"): Section "Mute groups": each group (✓ when the mix is in it; toggles)
· "New mute group with this mix" · — · Section "Linked faders": each fader link · "New fader link
with this mix" · [groups exist] — Submenu "Rename" (each group → rename dialog) · Submenu
"Delete" (each group, destructive). Linked faders move by the same dB together.
```

### OutputsGroup / OutputStrip
Group label "Outputs" [speaker]. Per active output pair a strip:
```
StripHeader: speaker icon / PairColorDot + RecallSafeBadge + title (numbers and name, "3/4 Monitor", or "1/2"; tip "Outputs 3/4 Monitor")
PairSourcesMenu: the mixes playing here (caption, 2 lines; ✓ per mix; tip "What these outputs play: the mixes (through the outputs' effect chain)")
StripFXList (pair chain)
FaderHeightHandle
[safety-muted] Button(red) "Safety mute" [octagon] ⇒ release ("Muted for safety: the level went far too high. Click to let these outputs play again.")
OutputControls: Mute · Toggle(button) "Mono" ("Hear these outputs in mono ((L + R) / 2 on both), to check the mix – the routing stays as it is") · LimiterMenu
FaderArea: Fader(−60…+1 dB from the volume, "Volume of the outputs (as the volume keys set it; double-click: 0 dB)") + PeakReadout + L/R meters with RMS + LoudnessMeter
LevelAndLoudness (the outgoing level, not the fader position)
Footer: Toggle(checkbox, small) "Volume keys" ("The keyboard's volume keys change these outputs") · Spacer · PostFaderButton · OutputLatencyText
Context menu: "Effects…" · "Single view…" · "Post-fader effects…" — RecallSafeToggle
```

### Audio processes (sheet)
Title "Audio processes" (title3); text "Every process that uses audio. ▶ plays now, ● records now.
Compare the PIDs with Firefox's about:processes."; MasterChain's capture diagnosis (input
channels, main tap, captures with ✓/✗, channels, level); Toggle "Only processes that play or
record"; table columns: state (▶/●) · PID · Bundle ID · Executable · Plays to; buttons "Copy as
text", "Close" (default). Refreshes every second.

## Tab "Matrix" (`RoutingMatrixView`)
Min 420 × 300. Scroll(both), content ≤ 720 wide, padding 10, sections:
```
Text "Input routing" (headline)
Text (caption, secondary) "Applications, inputs and MasterChain devices into the mixes. “New applications”: the mixes applications without a rule arrive in (several; the tray marks them). “Everything else”: what plays in no mix of its own – system sounds, applications without a strip."
InputMatrix
Divider
Row: "Output routing" (headline) · Spacer · StereoLinkButton
Text (caption) "The mixes onto the outputs, through the outputs' chains. A click routes left and right together (as they are or swapped; again: off); with “Unlink stereo pairs” (the chain open), only this point. Both sides on one channel: L+R. ⇄ swaps a pair's left and right."
OutputMatrix (or "Select an output device first.")
Divider
Text "Mute groups" (headline) · Text (caption) "Mixes in a mute group get its mute button in their strips: it mutes them all."
GroupMatrix(mute)
Divider
Text "Fader links" (headline) · Text (caption) "Linked mixes' faders move together, all at the same value."
GroupMatrix(link)
```

### GroupMatrix (mute groups, fader links)
Header row: per mix a column title (name, its color). A row per group: TextField "Name" (plain,
callout; edits the name) · IconButton *minus circle* ("Delete this group") · per mix a
MatrixCell (on = in the group; tips "Music is in Band – click: out" / "Music into Band").
Below: Button(borderless) "New mute group" / "New fader link" [+].

### InputMatrix
Label column 170 pt, one column per mix (70 pt), cells 24 pt high.
- Header row: per mix: color dot · tray icon (new apps arrive) · name (caption2 semibold).
- **Row "New applications"** (set apart: light accent background; label italic, secondary,
  tray icon): a cell per mix, on = new applications arrive there; the last marked one is
  blocked. Tips "New applications arrive in <mix> as well" / "… – click: not any more" /
  "New applications arrive in one mix at least – mark another mix first".
- **Row "Everything else"** (same background, a divider below): on = it plays in that mix;
  the last one blocked. Row tooltip = the Everything-else explanation; cell tips "Everything
  else (what plays in no mix of its own) into <mix> as well" / "… plays in <mix> – click:
  out" / "Everything else plays in one mix at least – route it into another mix first".
- Then the sources in a **stable order** (rows never jump when routed or unrouted), each once:
  applications (playing or in a mix) by name; the input channels in order, each stereo pair
  that is in a mix right after its two channels; MasterChain devices by name. A row not in any
  mix whose name equals a routed one is left out (duplicates).
- With "Show unassigned sources" the rows of sources in no mix are highlighted (fading in).
- Cell click: into the mix / out of it. Inputs that would feed back: an orange loop icon before
  the name (tooltip explains), cells orange and blocked unless already on ("Would feed back
  into MasterChain", "In <mix>, silent: it would feed back – click: out").

### OutputMatrix
One matrix with the mixes as targets: rows = each mix's L and R side ("Music L", "Music R" with
color dot and tray), columns = output channels grouped by pair, **then the other mixes**
(nested: a mix's sides into another mix, per channel); header: per pair "1/2" (numbers only,
the name in the tooltip) with its color dot and a ⇄ button ("Swap left and right of 1/2"),
then the channel numbers; per mix column its name (tip "Into Music (nested, after the fader)").
Cells into a mix that plays into this one are blocked (tip "Games plays into Music: that would
be a loop"); others "Music L plays into Games – click: off" / "Play Music L into Games". Cell = one routing point (mix side → channel).
Linked mode: a click sets the pair's straight or swapped routing (again: off); unlinked: the
single point. Tips "<Mix> L plays on 3 – click: off" / "Play <Mix> L on 3".
(Transposed form – channels down, mix sides across – is used in the menu bar.)

## Tab "Effects"
The effects window's content (effects-window.md) inside the mixer window, padding 12. It shows
the chain of the strip last touched in the Mixer tab (an output, a mix or a source). Adding (+,
double-click) and "Replace…" open the effects window with the plugin browser.

## Tab "Graph" (`AudioGraphView`)
Text (caption) "Drag a source onto a mix to move it there (⌥: add it there too), a mix onto
outputs to play it there. Dragged onto each other once more, two connected nodes come apart.
Right-click a node to take connections away, double-click it for its effects."
Zoom 50–250 % (pinch, ⌘+/−, buttons). Three columns (subheadline titles) in a Scroll(both):
**Sources** (not "Everything else"; idle devices if shown) · **Mixes** (+ "New mix" button) ·
**Outputs**. Bezier curves from a node's right edge to the next node's left edge, in the
target's color.

**NodeBox**: rounded rectangle; color bar (4 pt) at the left; icon 22 pt; title (callout
semibold, double-click renames mixes/devices); subtitle (caption, secondary: "3 FX", "2 FX
(bypassed)", "No effects", or the chain line); a tray icon and a stronger frame for mixes new
applications arrive in; highlighted while a drop target.
- Source node: drag to a mix (move; ⌘/⌥: add); drop a mix on it: into the mix, or out if it is
  in it; double-click: its chain; context: rename (device) · "Effects…" · "Also in mix" ▸ ·
  "Remove from <mix>" per mix. Tip: its mixes.
- Mix node: drag to outputs (play there) or onto a source; drop a source (move here, or out if
  already here; ⌘/⌥ copy), drop outputs (on/off); double-click: its chain; context "Effects…",
  "Input mixer…", "Off outputs 1/2" per pair, "Rename…", "Delete the mix".
- Output node: title = pair title; dimmed when inactive; drag onto a mix; drop a mix (on, or off
  if already); double-click: its chain; context "Effects…", "Single view…".
- Empty: "Nothing plays" / "Select an output device first." (caption, tertiary).

## Tab "Rules" (`AppRulesView`) – rules and defaults
Min 680 × 330, padding 14. Also shown in Settings → Rules/Defaults.
```
Text (callout, secondary, wraps) "What MasterChain does with an application on its own: leave it out of MasterChain (it plays as without it), or put it into a mix as soon as it plays – with a saved chain, if you like. A rule acts once each time the application starts, so taking it out of the mix by hand sticks. Applications without a rule are handled as set under “Defaults for new …”."
DefaultChainsView (box)
[none] "No rules yet." (secondary, centred, min height 80)
[else] List (inset style, swipe/⌫ deletes): AppRuleRow per rule
Row: Menu "Add a rule" [+]: running apps without a rule (or "No other running applications") · — · "Other application…" (file chooser in /Applications)
```
**DefaultChainsView** – Label "Defaults for new …" [stack] (semibold); rows with a 180 pt label:
- "New applications": NewAppMixesMenu "Into Music, Games" (200) · Picker "Chain": "Its own chain"
  / saved chains (tip "A saved chain each of these applications gets in its mixes (when its
  chain is still empty)"); below it StereoMixCapturePicker titled "Captured from" (410)
- Divider · "New mix": Picker "Chain" ("None" / saved chains)
- "New output": Picker "Pre" · Picker "Post" (saved chains) · Picker "Limiter": "Off" / ceilings
  (tip "The brickwall limiter a new output gets")
- "New output in the menu bar": Picker "Shows": "Pre and post" | "Pre" | "Post" | "Nothing" (tip
  "Which of a new output's chains the menu bar's effects show") · Picker "View": "As before" /
  Compact / List / One plugin (tip "How the menu bar's effects show a new output: compact, as a
  list, or one plugin at a time")
Tip of the box: "A saved chain a mix gets when it is made, and an output (its chain and its
post-fader chain) when it is there for the first time".

**AppRuleRow**: Toggle (on/off, "Rule on or off") · app icon 20 · name (tip: bundle ID) ·
Picker: "Leave out of MasterChain" · — · "Into “<mix>”" per mix ("– mix deleted –" when gone) ·
[into a mix] Picker: "Its own chain" / saved chains ("A saved chain the application gets in the
mix (when its chain is still empty)") · trash IconButton ("Delete the rule").

**NewAppMixesMenu**: a menu whose label is the chosen mixes' names (optionally prefixed
"Into"); items = all mixes with ✓; the last checked one is disabled. Tip "The mixes
applications that start playing without a rule arrive in (one strip in each, the same chain) –
several can be chosen".
