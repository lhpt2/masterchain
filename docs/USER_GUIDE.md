# User guide

Everything MasterChain does, in detail. For a short overview see the [README](../README.md).

## First steps

1. Click the speaker icon in the menu bar.
2. Choose your audio interface under **Output**.
3. In the **Outputs** list, pick a source for each channel, or choose a **preset**.
4. Set the **volume** per pair. With the keyboard button next to a slider, you choose whether
   that pair follows the volume keys.
5. Optionally, click a pair under **Effects** to open the effects editor. Add effects to the
   pair's chain, reorder or bypass them, and select one to edit its settings.
6. Turn MasterChain on with the switch at the top right.

It works best if you also set the same interface as the output device in System Settings.
Then system audio and MasterChain share the same clock. This is not required, though.

### Volume keys

With **Control with volume keys** enabled, MasterChain intercepts the volume up, down and mute
keys while it is playing, and changes only the pairs whose keyboard button is on. The system
volume stays untouched. If MasterChain is off, or no pair follows the keys, the keys work as
usual.

**About** (bottom of the menu) shows the version (with the commit and branch it was built from),
the edition (Full, Basic or Minimal), the license and the licenses of the bundled third-party code.

## Output features

- For **every output** of the interface, you choose what plays there: **Off**, **L**, **R** or
  **L+R** (mono sum)
- …or one of the interface's **inputs** (mono, the microphone button next to it): e.g. a
  microphone on outputs 3 and 4, or on free channels of BlackHole for other apps (choose an
  aggregate device of interface + BlackHole as output). The input then goes through that pair's
  effect chain and volume like the mix. Needs the microphone permission (asked the first time).
- **Capture** (in the menu, below the scene): whose output becomes the stereo mix. By default
  the **system output** (System Settings → Sound; MasterChain follows when it changes). Or a
  particular device, e.g. BlackHole: then only the apps playing there go through MasterChain.
  If that device isn't connected, the system output is captured. The choice is kept, and
  scenes save it too (loading one, also at launch, sets it; scenes of earlier versions leave it).
- Interfaces with many outputs show the first 4 pairs; *Show all outputs* unfolds the rest
  (scrollable above 12 channels)
- **Presets**: stereo on all pairs (1=L, 2=R, 3=L, 4=R …), only 1/2, mono on all, all off
- Channel names come from the driver when it reports them (e.g. "3: Line Out 3")
- Output pairs that are completely **Off** are hidden in the menu (volume and effects), the
  effects window and the rack; their settings are kept
- **Volume per output pair** (1/2, 3/4, …) with mute. Changes take effect immediately, without
  dropouts
- **Volume keys**: optionally, the keyboard volume keys control MasterChain instead of the
  system volume. You choose which pairs follow the keys (e.g. only 3/4). An on-screen display
  shows the level. Option+Shift gives fine steps, like in macOS
- **Effect chain per output pair**: up to 8 effects in series, each can be bypassed or
  reordered. For example, 1/2 without effects and 3/4 with a bass-boost EQ for a subwoofer
- **Built-in 10-band graphic EQ** (31 Hz – 16 kHz, ±12 dB, adjustable Q per band, preamp); each EQ has its own
  settings, saved and recalled with presets. The editor shows the frequency response and has curve presets
- **JSFX plugins** (REAPER's script effects) in the chain, hosted with
  [ysfx](https://github.com/JoepVanlier/ysfx). Their sliders appear as regular controls
- **Gain staging** (optional): input and output gain per effect (±24 dB) with peak meters,
  to drive plugins at the level they expect and match the level afterwards
- **Automatic gain compensation** per chain: the chain's output is kept as loud as its input
  (RMS over a few seconds, slowly followed, ±24 dB, paused in silence). In gain staging, **Out = In**
  sets an effect's output gain once so it is as loud as its input; below the button you see
  what a click would change (e.g. −3.2 dB) or a check mark when the effect is already matched
- **Bypass a whole chain** per pair with one click, right in the menu (power button), without
  losing the effects' own on/off settings
- **Saved effect chains** (like REAPER's FX chains) and **JSFX presets** in REAPER's RPL format,
  including the factory presets that come with many plugins
- Routing, volume and effect chains are saved **per audio interface**
- If you unplug the interface, the app stops. Plug it back in and it resumes
- Optional launch at login
- **No driver, no kernel extension, no reboot**. It is a regular app that you delete like any
  other

## Scenes, chains and presets

**Scenes** (the *Scene* menu at the top of the menu, above the interface) save the whole setup of
the selected interface in one file, like a meta preset: the outputs' routing, volumes
and mute, every pair's effect chain with all settings (and the plugins' sizes in the rack), chain
bypass, auto gain and colors – and, with the two options in the *Scene* menu (both on by default),
the window layout (open FX, EQ and rack windows with positions, sizes and placements) and the display
settings (glass windows, minimal title bars, reduce graphics load, compact rack, gain staging, menu
view). Loading one applies it to the selected interface; channels or pairs it doesn't have are left out. Scenes are `.mcscene` files in
`~/Library/Application Support/MasterChain/scenes`, written as CSON (readable, editable by hand;
JSON scenes of earlier versions load too). **At launch** in the *Scene* menu makes the interface start with a saved scene (per
interface); it takes precedence over the pairs' launch chains. A ✱ after the scene's name shows that the
setup changed since it was loaded or saved (window positions don't count).

The effects editor is laid out like REAPER's FX window: the chain is listed on the left (top to
bottom is the signal flow, with buttons to add, remove and reorder effects, and a right-click
menu), and the selected effect's settings are on the right.

Once a pair's chain was loaded from or saved as a named chain, the menu shows that name instead of
the list of effects (with ✱ after effects were added, removed or reordered).

**Chains** in the effects editor saves the current pair's chain under a name, and loads saved
chains into any pair: replacing its chain, or appended to it. Saved chains are REAPER FX chains
(`.RfxChain`) in `~/Library/Application Support/MasterChain/FXChains`, or in REAPER's FX chains
folder (Settings → Chains & presets → REAPER); both folders are listed, REAPER's own chains too.
REAPER opens them as they are: dry/wet is REAPER's own, the gain staging is the JSFX
`MasterChain/Gain` around the effect, the EQ is the JSFX `MasterChain/10-band EQ` (both put into
REAPER's Effects folder); what only MasterChain uses rides in blocks REAPER skips. They are
self-contained: EQ settings are stored in the file, so a chain also works on another Mac (JSFX
plugins are referenced by path, and their slider values are stored). With *Save FX window positions with the chain* (in the **Chains** menu), the open plugin windows of
the chain are stored too: position, size, placement and gain staging strips. *Restore FX window positions when loading* reopens them where they were (centered if that spot is on no connected
screen). Both options are on by default. A separate option, *Save and restore the rack window and
plugin sizes in the rack* (also on by default), stores the chain's own rack window (position, size,
placement) and each effect's size in the rack; loading the chain opens that rack window at the same
place. FX windows that are open when you quit MasterChain reopen at the next launch, at the same places. **At launch** (also in the **Chains** menu) sets what a pair starts with when MasterChain
launches: its last state (the default), or a saved chain with all its settings, including its FX
window positions. The setting is per pair and audio interface. Each EQ in a loaded chain gets its own copy of the
saved settings, so loading a chain never changes other EQs.

**Plugin presets** in the JSFX editor works like REAPER's preset menu:
- **Factory presets** come from the plugin's own preset library (an `.rpl` file next to the
  plugin), as in REAPER.
- **Save preset…** stores the current slider values (and the plugin's own data, `@serialize`)
  under a name, in REAPER's own preset files (`presets/js-<plugin>.ini`): in REAPER's presets
  folder when REAPER is installed (Settings → Chains & presets → REAPER), else in
  `~/Library/Application Support/MasterChain/presets`. Both are read, so presets saved in REAPER
  show up here and the other way round.

The **10-band EQ** has the same preset menu, in the same format: its factory presets are the
built-in curves, and your presets are those of its JSFX (`js-MasterChain_10-band EQ.ini`; sliders
1–10 are the band gains, 11–20 the Qs, 21 the preamp). A preset sets the EQ's bands, Qs and preamp.
(Earlier versions had named EQ profiles that EQs could share; they are gone. When you update, every
EQ keeps its current settings as its own.)

In the rack, each pair has a chains menu and each JSFX plugin a presets menu, too. Plugins with graphics
also have a zoom menu (magnifying glass) that sets their size in the rack: *Fit to rack*, *Fill rack width*
(scales with the window) or 50 to 200 % of the plugin's own size, saved per effect. Zoomed graphics stay centered in the rack. You can also drag the handle at the bottom right of a plugin's graphics
to resize it, and double-click the handle to fit it to the rack again. Graphics wider than the
rack scroll sideways.

## Command line, Shortcuts and hotkeys

MasterChain takes commands as `masterchain://` URLs, so scenes and chains can be loaded without
the menu. `make install` installs the `masterchain` command-line tool for them:

```bash
masterchain scene "Live"
```
```bash
masterchain chain 3/4 "Vocal"
```

- `masterchain scene <name>` loads a scene
- `masterchain chain <output> <name> [--append]` loads a saved chain on an output pair; the
  output is a pair (`3/4`) or one of its channels (`3`)
- `masterchain bypass <output> [on|off]` bypasses a pair's chain (without on/off: toggles)
- `masterchain effects [show|hide|toggle] [output]` shows, hides or toggles the effects window
  (with an output: shows that pair)
- `masterchain rack [show|hide|toggle] [output]` does the same for a rack window (without an
  output: the chain of 1/2)
- `masterchain menu [show|hide|toggle]` opens or closes the menu bar menu
- `masterchain overview [show]` shows the overview window (without `show`: toggles its overlay);
  `masterchain mixer [mixer|matrix|effects|graph|rules]` shows the mixer window at that tab
  (`masterchain matrix`, `rules`, `graph` for short);
  `masterchain settings` the settings. As URLs, `&action=toggle` (`?action=toggle`) closes the
  window again if it shows that already, e.g. `masterchain://mixer?tab=matrix&action=toggle`;
  `masterchain://overview?action=toggle` opens or closes the overview window
- `masterchain start`, `stop`, `toggle` switch the audio on or off; `restart-audio` sets it up
  anew; `quit` quits MasterChain, `restart` quits it and launches it again
- `masterchain list scenes` or `list chains` lists what's saved

The same works with `open "masterchain://scene?name=Live"` or
`open "masterchain://chain?output=3/4&name=Vocal"`. For **hotkeys**, run these from the
Shortcuts app ("Open URLs" or "Run Shell Script", then assign a keyboard shortcut), Raycast or
Alfred.

## Remote control: OSC and MIDI

Settings → Remote control. **OSC** uses REAPER's addresses and pattern files (`.ReaperOSC`), so
controller layouts made for REAPER (TouchOSC, Open Stage Control …) work as they are, and a
pattern file of REAPER's can be chosen. Tracks are numbered as in a REAPER project exported from
the mixer – each mix, then its sources – so `/track/2/volume 0.5` moves the second strip's fader
to its middle, `/track/2/mute 1` mutes it, `/track/1/fx/1/bypass 0` bypasses its first effect;
`/master/…` is outputs 1/2. MasterChain's own messages: `/masterchain/output/<n>/volume|mute|bypass|chain`,
`/masterchain/scene "Live"`, `/masterchain/mute` (safety mute), `/masterchain/refresh` (all feedback again), `/masterchain/volumekeys/volume|mute` (everything the volume keys change, as one fader: each moves by the same amount; feedback with their names), `/masterchain/track|output/<n>/color` (feedback: the colour as "#RRGGBB"), `/masterchain/group/<n>/mute` (the
*n*-th mute group; `…/toggle` switches). Feedback goes to the host and
port set, or back to the device that sends – for every track, or as many as *Feedback for tracks* says. **modue** control decks: the MasterChain plugin
([lhpt2/masterchain-modue](https://github.com/lhpt2/masterchain-modue)) sends these messages (see its README). **MIDI**: choose what a control moves, press
*Learn*, move the control; with a MIDI output chosen, motor faders and LEDs follow.

## Rules for applications

**Rules…** (in the mixer, the menu and Settings → Windows) tells MasterChain what to do with an
application on its own: *Leave out of the stereo mix* (it plays as without MasterChain), or
*Into* a mix (or into the stereo mix with settings of its own) as soon as it plays – optionally
with a saved chain, which it gets when its chain is still empty. A rule acts once per launch of
the application; taking it out of the mix by hand sticks until it starts again.

## Input mixer

The **Input mixer** (the mixer button in the menu) makes mixes of **running applications** and the
interface's **inputs** (mono, or two as a stereo pair). It looks like REAPER's mixer: a vertical
channel strip per source – icon and name on top, its effects, pan, mute, fader with meter – and
after a mix's sources the mix's own strip (name, its own effects, pan, mute, fader, meters, and
below them its outputs). On the right, always, the **Stereo mix**: all applications that are in no
mix (its own effects, volume and mute before the routing, and the output pairs that play it). The
handle above the pan controls changes the height of all faders together.

A mix never goes to an output directly; like the stereo mix it always runs through the output
pair's effect chain. Any combination of mixes can play on a pair: choose them with the mixes
button next to each pair in the menu, or with *Outputs* in a mix's strip – both show the same.

**Stereo and mono outputs.** Settings → Audio (also the mixer window's *Audio* tab), the channel
list: each output is a box with its channels – your name for each and the interface channel it
plays on. *Stereo* plays on two channels, *Mono* on one ((L + R) / 2, its second channel free for
another output; the output strip's *Mono* button stays on). Any interface channels make an
output: put its channels on them. *Add a stereo output* / *Add a mono output* adds one at the end;
the minus removes an output (the ones after it move up). An output keeps its number, so its
chain, volume, name and OSC address stay with it when you switch between stereo and mono.

**Surround outputs** (the full edition): an output can also have 4 (quad), 6 (5.1) or 8 (7.1)
channels – choose it in the output's box, or *Add a surround output*. The outputs after it become
its channels (with the interface channels they are on). In the mixer it is one strip – one fader,
mute and limiter for all its channels, a meter per channel; a mix's *Outputs* menu puts each of
the mix's channels on the output's channel of the same number (5.1: L, R, C, LFE, Ls, Rs). For
now its effect chain runs on its first two channels only (each further pair keeps a chain of its
own, in the effects window).

Each source runs through an **effect chain** (edited in the effects window, under *Mixer sources*);
these chains work like the pairs' ones, automatic gain compensation included. Each **mix** has a
chain of its own too, on the sum of its sources before its pan and fader, and so has the **stereo
mix**, on all of it before its volume (the effects window's *Mixes* menu, the strips' FX lists, a
rack of their own).
By default a source has one chain for all mixes it is in, and it runs only once. A mix can give a
source a chain of its own (the link button in its strip, or its context menu), or use the chain
another mix gave it – mixes that use the same chain share it, so it runs once for all of them.

**Drag** a source by its head onto another mix to move it there, or onto the stereo mix to take
it out of its mix. The stereo mix shows a strip for every application playing in it, with its own chain and
fader like a mix's sources (it is captured on its own once you change something); drag one
onto a mix to move it there.

**MasterChain devices** (for apps' output settings, browser tabs): the mixer's menu
*MasterChain devices* (or *Add source* → *Create MasterChain devices*) makes "MasterChain Tab
1–4", audio devices other applications can play to; *Add a MasterChain device* makes more (up
to 16), *Remove* takes the added ones away again. A source "MasterChain Tab n" takes whatever
plays to that device (muted there). Apps with an output setting (Discord, Zoom, OBS, …) can be
set to one directly; a Firefox extension that sends a browser tab to one is on the branch
`feature-firefox-tabs` (`Extensions/firefox`).

An application in a mix is taken out of the stereo mix and plays only through its mixes. It gets a
tap of its own (with its helper processes, e.g. a browser's); when it starts or quits, the taps
follow. Mixes are saved for all interfaces and with scenes (mixes, the stereo mix and the sources' chains) and play on the interface
MasterChain plays to.

## Rack

The rack starts **compact**: only the plugins' graphics and the EQ curves, without name tags (hover for the name) and without the chain's header row (the color frame marks the pair); bypassed effects are left out (double-click an EQ curve to open it in its own window). The dial button in the rack's title bar shows all controls; the title bar also has gain
staging, the effects window and the placement buttons.

**Rack** in the menu opens one chain in a rack window of its own – an output pair's, the stereo
mix's or a mix's (the mixer's strips open their sources' and mixes' racks too) – so you can place
each chain separately. Each rack window has its own placement, size
and position. The rack shows each chain's volume, EQ curves and
the plugins' graphics, each effect with a power button (a bypassed effect shrinks to its line). JSFX plugins without graphics show
their controls (sliders and menus) right in the rack. For plugins with graphics and for the
10-band EQ (bands, Q and preamp), the controls are under *Controls*, collapsed by default. With
With gain staging on (the gauge button in the title bar of the rack and effects windows), each effect also shows its input/output gain knobs and meters.
Plugin graphics are resized with the magnifier menu or the handle in their corner; an EQ curve's
height the same way (its handle drags up and down). These sizes are kept between launches, also
for pairs that start with a saved chain. In the effects window, plugin graphics scale with the
window, and the grip below the EQ curve changes its height (double-click for the default). At the top you choose where the rack
sits:
- **Window:** a regular window.
- **Always on top:** above all other windows, on all Spaces.
- **On desktop:** behind all windows on the desktop, on all Spaces, like a desktop widget.

The rack remembers its size and position and reopens at launch if it was open. (A real macOS
widget isn't possible here: widgets are static snapshots and can't show live graphics or take
mouse input.)

All views of a plugin share one renderer, so `@gfx` runs once per plugin, however many places
show it.

The browser marks plugins with graphics with a badge.

## JSFX plugins

In the effects editor, choose **Add effect → JSFX plugin…**. A browser lists all plugins found
in the **search folders**, with their names from the plugins' `desc:` lines. Type to filter by
name, folder or tag, and double-click a plugin to add it. By default, the search folder is
REAPER's Effects folder (`~/Library/Application Support/REAPER/Effects`). Under *Search folders*
you can add your own folders or remove them. *Other file…* picks a plugin anywhere else.
Files the plugin imports (e.g. `*.jsfx-inc`) are found in the plugin's folder tree, like in
REAPER.

MasterChain builds a control for every slider the plugin declares: a slider for numeric values,
a menu for choices. Right-click a control to reset it. *Reload* loads the file again after you
edited it. If a plugin fails to compile, the error is shown and the audio passes through
unchanged.

The **10-band EQ** can open in its own window too (*Open in window* in the effects editor, or
the window buttons in the menu and rack). It shows the EQ curve; the gain staging button in its
title bar folds out the In/Out strips and the band controls. EQ windows have the same placement,
color and title as plugin windows, reopen at launch and are saved with chains.

Plugins with their own graphics (`@gfx`) show their user interface directly in the effects
editor, above the generated slider controls. **Open in window** opens it in a separate window.
Resizing that window zooms the plugin; the other views keep the plugin's own size. For plugins
with resizable interfaces, the ↖↘ button in the title bar lets the plugin follow the window size
instead. The graphics run at the frame rate the
plugin asks for. Mouse, mouse wheel, keyboard, context menus (`gfx_showmenu`) and cursors work.
Dropping files and docking (`gfx_dock`) don't.

In the mixer's strips (the eye next to an effect), a JSFX plugin runs **embedded**, as in
REAPER's track and mixer panels: it draws at the strip's width and knows it is embedded
(`gfx_ext_flags & 1`), so plugins with a compact view show that. Drag the handle below the view
to change its height (kept per effect, the same in every strip; it starts at the height the
plugin asks for if it is drawn as a mixer strip, else 60 points, and a double-click goes back to it) – plugins drawn as a whole channel strip need a tall place to show all of it.
A plugin whose `@gfx` line asks for a size higher than wide is drawn as a mixer strip: the view
has that width and height, centered in the strip – like a REAPER mixer strip. Any other (a wide
size or none, e.g. ReEQ) gets the strip's width and 60 points, at most 160, like REAPER's track
panel. **Free scaling** (the handle's menu, or the effect's) lifts that: the first get the
strip's whole width, the others may be as high as any other.

The **Category** menu filters by the plugins' tags (from their `tags:` lines, e.g. *dynamics*,
*eq*, *delay*) or by folder. **Only audio effects** hides plugins that don't process the
incoming audio: MIDI tools, synths, samplers and generators. MasterChain recognizes them by their
tags, by `in_pin:none`, or by code that writes audio samples without ever reading them.

A plugin window's title shows the plugin, the outputs it is on and its place in the chain
(e.g. "Distressor — Outputs 3/4 · Plugin 2 of 3"). Plugin windows have placement buttons in their title bar, like the rack: window, always on top,
or on the desktop (saved per plugin). The dial button next to them shows gain staging
strips left and right of the plugin: input gain and meter on the left, output gain, meter and
*Out = In* on the right (saved per plugin; the window grows by the strips, so the plugin keeps its
size).

The menu's *Effects* section has three views: **Compact** (one line per pair), **List** (every
effect of the chain with a bypass checkbox and buttons to open its own window or show it in the
effects window), and **One plugin** (one effect at a time with its graphics or EQ curve; ‹ ›
switch between the effects of the chain). The list is the default; the view you choose is remembered. The color dot next to each pair (in *Volume* and *Effects*; an empty ring while it's off) turns on
**color coding by output pair**: each pair gets a color (click its dot to pick one of 8 colors, or *Custom color…* for any color), and its
effects are marked with it in the menu, the rack, the effects window, and in the FX windows' title
bar, next to the outputs they are on. FX windows get a tinted title bar and a thin colored frame; EQ windows get a hint of color in the title bar and a hairline frame, the
effects window the faintest tint in its title bar; a rack of a single chain is framed and tinted
with a thin colored frame.

**Glass windows** (in the menu's *…* button) gives the rack, effects, FX and EQ windows a
translucent background: Liquid Glass on macOS 26 (when built with Xcode 26), the frosted blur of
earlier macOS versions otherwise. The pair colors tint the glass. EQ curves keep a solid backing
so they stay readable on any background.

**Reduce graphics load** (same menu) refreshes plugin graphics (at most 15 frames per second),
level meters, Audio Unit previews and parameter lists less often, and the rack shows Audio Units as a line instead of their live interface, to keep the Mac responsive with many plugins on screen. The
audio is not affected.

**Minimal title bars** (same menu) hides the title of FX, EQ and rack windows and makes their
title bar see-through, so they look more like widgets. The window buttons and the controls on the
right stay (of the window buttons only close), and you still drag the window by its title bar.

## Audio Units (Full version, work in progress)

**Add** in the effects window (or a double-click on the empty space of the chain list; *Replace…* when you right-click an effect) opens one plugin browser for
all formats, like REAPER's: the built-in EQ, JSFX plugins and the Audio Unit effects installed on this Mac
(AUv2 and AUv3), with categories (format, JSFX tags and folders, AU manufacturers) and search. Audio Units are
the ones macOS has registered (AUv2 in `/Library/Audio/Plug-Ins/Components` or
`~/Library/Audio/Plug-Ins/Components`, AUv3 with their app); *Show AU folder* (in the row under the search field) opens the latter,
*Reload* reads them again (the list also updates by itself when plugins are installed), and
*Hide Apple's effects* leaves out the ones macOS brings along. An Audio Unit runs in the chain like any other effect: bypass, gain staging, Out = In,
saved chains. *Open in window* shows its own interface (or the generic one macOS provides), which scales with the window (keeping its proportions); the
effects window shows its interface too (scaled), or with *Controls* its parameters as sliders; the rack shows its interface too (scaled to the rack's width; parameters under *Controls*). Its settings are saved with the
slot (every 30 seconds, when its window closes, when a chain is saved and when MasterChain quits).
**Presets** (effects window and rack): the unit's own factory presets, and your presets as
`.aupreset` files in `~/Library/Audio/Presets/<manufacturer>/<plugin>` – the folder Logic and
GarageBand use, so presets are shared with them. Not yet: reopening their windows at launch.

## CLAP effects (Full version, branch `feature-clap`)

The plugin browser lists the CLAP effects in `~/Library/Audio/Plug-Ins/CLAP`,
`/Library/Audio/Plug-Ins/CLAP` and `$CLAP_PATH` (by vendor; *Show CLAP folder* opens the first,
*Reload* looks again). They run in the shared engine with the same CLAP host as the Linux
version: bypass, gain staging, dry/wet with their latency, Out = In. Their parameters are sliders
(menus for named values) in the effects window and under *Controls* in the rack; their whole
state (CLAP state extension) is saved with the slot, chains and scenes – in the Linux version's
format, so chains move between the two. Their own interfaces show in their window, in the
effects window (*Interface | Controls*), the rack and the mixer – one place at a time (CLAP gives
a plugin one interface), filling the width there (resizable ones take it, the others are scaled).

A plugin installed both as Audio Unit and as CLAP can switch format in place (*Use the CLAP
version* / *Use the Audio Unit version* in the effect's context menu; offered in the effects
window when the plugin of a loaded chain or scene isn't installed here, but its other format is).
Its whole state carries over for plugins made with JUCE, else its parameters by name.

## JSFX limitations and licenses

Not supported (yet): MIDI, file sliders, and saving the
plugin's internal state (`@serialize`). Only the slider values are saved. Plugins that need more
than two inputs (e.g. sidechain) get silence on the extra inputs.

Check the license of a JSFX before you use it outside REAPER. Many free JSFX can be used
anywhere, but the effects that ship with REAPER are licensed for use with REAPER.

