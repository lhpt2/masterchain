# Changelog

MasterChain for macOS comes in three editions built from the same code (see
`Sources/MasterChain/Features.swift`): **Minimal** (menu bar and the 10-band EQ only), **Basic**
(EQ, JSFX and Audio Units; no CLAP, multichannel or separate clock interface) and **Full**
(everything). Earlier versions had four editions on separate branches (Minimal, Basic, Graphics,
Full); entries marked with an edition refer to those.

From 1.1 on (`rust-foundation`), the Full edition runs on the shared Rust engine that the Linux
version uses too.

## Unreleased

- The volume keys' color (their first output pair's, else their first mix's): sent over OSC as `/masterchain/volumekeys/color` (the modue plugin's master select button), and in the overlay for them set from a controller.
- Colors for color blindness (Settings → Routing → Colors): Okabe & Ito's palette instead of the eight standard colors, automatic distinct colors turned into the nearest of them; on by itself with macOS's "Differentiate without color". Everything colored follows – mixer, menu bar, matrix, overlay and the colors sent over OSC (the modue plugin's buttons). Chosen custom colors stay as they are.

## 9.5 – 2027-01-02

- Volume overlay in the mixer's colors (color coding on): its number on its color in front of the name (a dot where there is no number), the bar in its color, the linked strips each on its color – in white or black, whichever reads better.
- Volume overlay redesigned: the name in full on a line of its own (two if need be), the pair's number quieter in front of it, the overlay as wide as the name needs (260–460 points; linked strips widen it only as far as their short form needs); the level with its percentage beside the bar; linked strips centered below.
- Shorter names for channels of an interface that isn't there: "(n/a)" instead of "(missing)" (German too), and a channel the driver only numbers as the interface's name with the number – "Scarlett 1/2 (n/a)", was "Scarlett: Output 1/2 (missing)".
- Volume overlay: linked strips that don't fit by name are shown short (outputs by their numbers, others abbreviated), so all of them are seen.
- Mixer's Audio tab: "All settings…" at the top, outside the scrolling form.
- Volume overlay: the linked strips that moved with it on a line of their own, with the chain symbol, the overlay wider then (they were squeezed into the name's line).
- `Tools/build-base-device.sh`: builds and installs a BlackHole of its own ("MasterChainBase 16ch") to make MasterChain's devices on, for surround.
- README: surround needs a multichannel device to make MasterChain's devices on (BlackHole 16ch, ideally a build of its own).
- Applications that Core Audio says play to the device "MasterChain System" is made on (e.g. BlackHole) instead of to it – Electron apps such as VacuumTube – count as playing to the system output: they were left out of the stereo mix and never routed to the mix for new applications, and played nowhere.
- Opening or moving a window no longer writes current.mcscene and settings.cson: only a change of MasterChain's own settings does (macOS keeps window frames in the same defaults, and every change there counted).
- The spinner for a window being opened says which: Overview, Mixer, Matrix, Effects, Settings, Rack and so on.
- Less work on the main thread: the routing matrix uses the known feedback inputs instead of asking Core Audio for each row while drawing; the application rules look up only the applications that play, by their bundle ID.
- The spinner for a window being opened is a panel of its own: the volume overlay (empty: 0 %, muted) no longer shows with it.
- Mixer and overview open faster with many strips: only the strips and columns in view are made and laid out (lazy stacks).
- Mixer window opens much faster: how much room a tab needs is reported from its scroll view directly, no longer as a preference gathered at the window's root (that laid the whole mixer out again – over two seconds in a profile).
- Audio Unit interfaces in the mixer, overview and racks are asked for after the window around them has been drawn: the window shows at once, the plugins' interfaces follow.
- Overview overlay: opens faster the second time on – it keeps its look while hidden (changing the window's style laid the whole overview out anew each time).
- A window opened by a `masterchain://` command (overview, mixer and its tabs, effects, settings, rack – from a controller, the modue plugin, the command line) shows a spinner where the volume overlay appears while it is made.
- Shorter marks for channels: a placeholder's "(empty)" (German "(leer)"), an interface's that isn't there "(missing)" ("(fehlt)"), were "(placeholder)" and "(not there)".
- Output pair names of an interface that isn't there: the mark once, at the end – "HDMI L/R (not there)", was "HDMI L (not there)/R (not there)"; a numbered one without the word "Output": "3/4 (not there)", "3/4 (placeholder)".
- Volume overlay: a muted fader's level stays shown, greyed out (was an empty bar).
- Remote control: output pairs by their names in the feedback (`/masterchain/output/n/name`: "5/6 HDMI", was only "5/6") and in the volume overlay. `/masterchain/overlay` with a fader's volume address shows its volume overlay without moving it (the modue plugin does on a fader select).
- Volume keys: louder or softer no longer unmutes muted outputs and mixes – they stay muted (their level still changes); the mute key unmutes them.
- Volume overlay: a click on its speaker mutes or unmutes what it shows (the volume keys' outputs and mixes, or the fader a controller moved); it stays a moment longer.
- Mixer: the volume keys' checkbox below the fader is on mix strips too (not only outputs), and narrow – a speaker instead of the words, the name in its tooltip – so it fits any strip.
- Mixer, groups bar: *Volume keys* – a fixed group under the fader links with the output pairs and mixes the volume keys (and OSC) move, each by as much (as VCA); chosen in its menu, the same switches as the menu bar's and the settings'.
- Mixer window, Audio tab: an *All settings…* button opens the settings window.
- Fixed: a rack window (single view) opened from the menu bar or the mixer could show empty places for its effects – their interfaces (Audio Units, CLAP) stayed where they were shown before (the effects window, the overview); they come into the rack now. A single view stored without its rack shows its chain again.
- Volume overlay: the strips whose faders moved with it through a link group, after its name with a chain symbol – "Out 1/2 (🔗 Music, Out 3/4)" (volume keys and remote control).
- README: JSFX plugins to try (Tukan Studios, ReEQ, luneo's REAPository with its loudness meter), installed with ReaPack if you use REAPER.
- `make dist` makes only the DMG (no ZIP any more: nothing used it).
## 9.4.1 – 2027-01-02

- Link groups: a strip added to a link is VCA at first (its fader moves the others by as much, and it keeps its own value – it no longer jumps to the others'); mimic can still be chosen per strip.
- Menu bar: the clip message's buttons (Show, Reset) on a line of their own – next to the text they showed only "…".
- Fixed: an output with its limiter on showed as clipping (meters and clip lamp) though it was limited – its meters showed the level before the limiter. They show what goes out now (after the limiter and the post-fader chain), and the clip lamp lights only above 0 dBFS (a limiter at 0 dB reaches it, not more).
- Build: a build for this Mac only names its architecture to Swift too – a build system that builds release for Intel as well (swiftbuild) failed to link (the Rust library is built for this Mac only).
## 9.4 – 2027-01-02

- Multichannel and upmixed strips show their source's input gain and polarity at the top, as a stereo strip does (for all their channels).
- Fixed: a multichannel or upmixed source's input gain and polarity (set on its stereo strip) worked only on its first channel – its left was louder than its right. They work on all its channels now.
- Upmix: the center is found per band (200 Hz – 1 kHz and 1 – 6 kHz, each with its own share; none below or above, so bass and air stay in L and R), all bands in phase (Linkwitz-Riley splits with allpasses), without latency. Fewer artefacts: a voice no longer pulls every other instrument into the center with it.
- Upmix: the center is taken out of L and R – what both sides have in common (by how alike they are, smoothed over about 50 ms) goes to C, as loud as it was on two speakers; what is panned stays on its side. Settings → Mixer: the center's and the LFE's level (-6 … +12 dB; the LFE +6 dB at first), and L and R full range (not high-passed).
- Upmix: a stereo source in a multichannel mix can play as L, R, C and LFE ("Upmix to L, R, C, LFE" in its channels menu) – a strip each with its own chain. L and R high-passed, the center their mid at -3 dB high-passed, the LFE the mid low-passed; a Linkwitz-Riley crossover (24 dB/octave, 60–200 Hz in Settings → Mixer, 120 Hz at first), so highs and lows add up flat. In a stereo mix it plays L and R with the LFE on both.
- Mixer: a mix shows as multichannel (a meter per channel, a row per channel in its channel matrix – else L and R) only while one of its multichannel sources shows its channels' strips. One hidden as idle ("Show idle" options) leaves it a plain stereo mix there; it switches over once such strips show.
- Fixed: an application that moved to a surround device (VLC to BlackHole 16ch) stayed captured in stereo until MasterChain restarted. Its tap follows the device it plays to now (checked once a second, off the main thread; not while it plays nowhere, so a stopping application doesn't make the aggregate reconfigure – a dropout for everything), and its strips get its channels.
- A mix's channel matrix (below it): each output column and cell names its output channel in its tooltip ("C → 3: Center"); a mono output's right column (its placeholder) shows and sets its left channel.
- Fixed: an application changing its format while playing (stereo → 5.1) could make other captures read its channels (Firefox's left/right on VLC's C/LFE): the captures' channels are followed once a second (read off the main thread) and laid out anew when they change.
- A mix channel routed to a mono output's right channel (its placeholder) plays on its left one (unless the mix plays there anyway: a stereo mix on a mono output still plays its left side).
- Mono outputs are named by their left channel alone (not "Monitor / Output 4" with the placeholder's name).
- Multichannel strips: the menu of the mix channel a channel plays on names the outputs of each ("C → 3: Center"), its tooltip too.
- Multichannel sources: "Mix down to stereo" (their channels menu, in a multichannel mix) plays one as a stereo strip mixed down (or a pair of its channels, as in a stereo mix) instead of a column per channel. Settings → Mixer: how long a source plays on fewer channels before its strip has fewer (2 s … 60 s, or never), and how long it is silent before it is stereo again (30 s … 15 min, or never).
- Fixed: a mix kept more than two meters after a multichannel source stopped (hidden as idle, it still counted as wide). A source silent for a minute goes back to stereo.
- Multichannel strips: the fader height bar really at the other strips' height (below it they now take as much room as a stereo strip's pan and level).
- Multichannel sources: whether more than two channels play is told more reliably – a channel counts above -60 dB (not noise or an upmix's leak), more channels once heard two seconds running, back to stereo (two meters) after 5 s of sound on two. Their strip shows its channels ("6 ch") above the fader height bar as a stereo strip does, and the channel names in the columns' FX bars, so the fader height bar is as high as in the other strips.
## 9.3 – 2027-01-02

- The mixer's "More" menu no longer mentions the REAPER export and import (removed) in its tooltip.
- Fixed: a double-click on a mix or source fader set 0 dB again (the fader dragged live put its old value back when the click ended).
- Smoother still: the running applications are read in the background (the main thread stalled once a second for them), and the outputs' numbered names ("Output n") are localized once, not for every channel on every redraw.
- Mix and source faders dragged live: while dragged, a fader shows its value itself and takes it straight to the engine; the mixes (undo, saving, remote feedback) get it when it is let go – the mixer is no longer drawn anew on every step. Faders in a link, and several marked strips, move as before (the others follow on every step).
- Smoother faders: the running applications are asked of macOS once a second (not on every redraw of the mixer), and the mixes' sources for the chains' layout are kept until the mixes change (not worked out of all mixes many times per redraw).
- Smoother faders (all of them): the main thread no longer lists every audio process on each redraw of the mixer (programs without an app, kept a second) or every two seconds for the stereo mix's exclusions (now read off the main thread); the scenes menu no longer reads every scene file on each redraw, the interface combination isn't decoded anew on each.
- Mix and source faders: the engine's source list and the captured applications are no longer worked out anew (two calls with all mixes as JSON) on every step of a drag – they are kept by the mixes' sources, not their levels.
- Mix and source faders as quick as the output faders: a drag that changes only levels sends them to the Rust foundation as a list of numbers (`mc_mixer_push_levels`), which sets the engine's gains itself – no JSON, no plan of all mixes in the app.
- Mute buttons and single steps reach the engine at once again; only steps faster than a frame (a fader drag) are pushed together.
- Mix and source faders smoother still: a level changing asks only the gains anew (not the channels, strips and routing worked out of a mix), and the steps of a drag that come together go to the engine as one push.
- Faders of mixes (multichannel ones most) no longer lag: what is worked out of a mix or source is asked of the Rust foundation only when read (not for every copy made on the way to the engine), the mixes cross as JSON once per call instead of twice, and the captured applications are kept while the mixes stay the same.
- The input mixer's rules live in the Rust foundation alone (`masterchain_core::mixer`): channels, lanes, strips, gains, where a mix plays and into which mixes, and everything the engine takes of the mixes (`engine_plan`, one call per change instead of working it out in Swift). The Swift values keep what is worked out of them (`facts`), asked anew once per change. Fixes along the way: the Rust side knew neither strips nor multichannel mixes (the source list for the engine now counts strips on every system), and a mix whose lanes didn't all fit into the engine could index past them.
- Removed: exporting the mixes as a REAPER track template or project, and importing mixes from REAPER (the mixer's ⋯ menu → REAPER). Chains (`.RfxChain`) and JSFX presets stay in REAPER's formats.

## 9.2 – 2027-01-02

- OSC: mixes and sources have addresses of their own besides the tracks – by number (`/masterchain/mix/2/volume`, `/masterchain/mix/1/source/3/mute`: the mixer's order, a source's place in its mix) and by name (`/masterchain/mix/Music/volume/db`, `/masterchain/mix/Stream/source/Spotify/solo`; spaces as `_`, any case): volume, pan, mute, solo, meters, effects; with feedback to both, and in MIDI learning's list.
- Mixer: a source gets as many strips as channels actually play – a stereo or mono application on a device of 16 channels is one stereo strip (it got six), 5.1 six; after 10 s of sound on fewer channels it goes back (a pause keeps them), and its mix with it (back to two meters). A multichannel source's strip has the "6 ch" menu too, like a stereo one's "2 ch".
- Mixer: a multichannel mix's strip has a meter per channel (6 for 5.1, 8 for 7.1) instead of two showing only its first pair; its fader sets all its channels, as before.
- Mixer: a mono output's strip and a multichannel source's channel strips (L, R, C, LFE, …) have one meter instead of two – they are one channel each.
- Fixed: a multichannel mix put on an output pair (its Outputs menu) played only its first two channels there. Its channels from 3 on now go on the output channels after the pair's (a 7.1 mix on 1/2: on 1–8), as into a nested mix – unless the matrix is set to single points; taken off the pair, they leave too.
- Mixer: fader links per fader as VCA or mimic – click the link symbol in a strip. A VCA fader moves the others of its link by as many dB (their distances kept); a mimic fader (as before) sets them to its value. And outputs in the same group (link or mute group) stand side by side among the output strips.
- Mixer: the link symbol's third state – off for one movement: the fader moves alone once (a drag, a double click, a key), then its link is back as it was. Click cycles mimic → VCA → off.
- Fixed: moving output strips (dragged or *Move left*/*Move right*) and the link symbol's OFF state didn't show until something else redrew the mixer.
- Mixer: *Leave the link* in the link symbol's context menu takes a strip out of its fader link (a link left with one strip goes). Fixed: the link symbol's OFF state didn't show – the click that turned it on turned it off again.
- Mixer: a VCA fader in a link keeps its distance also when a mimic fader of the link moves – it follows by as many dB instead of jumping to its value.
- Mixer: a fader's link off for one movement – ⌥-click the link symbol (or its context menu): the fader moves alone once (a drag, a double click, a key), then its link is back as it was, mimic or VCA; the link symbol shows its mode again once the movement is over (the mouse button up). A click elsewhere (that moves no fader with its link off) puts it back on too. A click switches mimic/VCA.
- Mixer: output strips can be put in any order – drag one by its speaker icon onto another to put it in that one's place (dragged to the right: after it; kept), or *Move left*/*Move right* in its context menu.
- Mixer: fader links per fader as VCA or mimic – click the link symbol in a strip. A VCA fader moves the others of its link by as many dB (their distances kept); a mimic fader (as before) sets them to its value. 
- Mono outputs play their left side only, at its level, instead of (L + R) / 2: something on the left only (a mono source) lost half its level (−6 dB). Route what a mono output should play onto its left side. The Mono button of a stereo output (a check) stays (L + R) / 2.
- Fixed: programs started in a terminal (mpv, sox, …) couldn't be routed – they have no bundle ID, so no tap was made for them and they weren't offered as sources. They are now, by their executable's name (while they use audio). Their strips show in the mixer while they play.
- Outputs stereo or mono: in Settings → Audio (and the mixer's Audio tab) the outputs are boxes with their channels – your names and the interface channels they play on – each *Stereo* (two channels) or *Mono* (one; (L + R) / 2, its second channel free). Any interface channels make an output. Outputs are added as stereo or mono and removed whole. An output keeps its number, so its chain, volume, name and OSC address stay with it. Works with one interface too.
- Mixer window: an Audio tab with the audio settings (the interface, the combined interfaces and their channels, real time, safety, channel names, MasterChain devices), the same as in the settings window.

## 9.1.2 – 2027-01-01

- Fixed: the ＋ (add an effect) in the FX bar of mix and output strips couldn't be clicked (on its right part): the strip's width handle covered it. The handle is now 8 points wide, centred on the strip's border, and stays out of the strip's controls.
- The modue plugin moved out of this repository: it is in its own repository, lhpt2/masterchain-modue (with its history); `integrations/modue` is gone.
- modue plugin 1.0.1.
- modue plugin: Slide's LEDs and motor fader no longer jump back while moving (late feedback ignored for a moment), and feedback arrives sooner (see integrations/modue/CHANGELOG.md).

## 9.1.1 – 2027-01-01

- Code: the minimal edition builds again (a JSFX plugin's `@gfx` size is asked for only where plugins have graphics).

## 9.1 – 2027-01-01

- Mixer: strips are at least 120 points wide (was 80; the usual width 120, was 108), so the fader, the meters with their peak readout and the mute group column fit; narrower saved widths are raised.
- Mixer: a strip's mute group buttons (and its fader link) are a column beside its meters, from the top down, instead of in the row with mute and solo, so none of them crowd each other; an output strip's limiter goes to a second row when the strip is narrow.
- Mixer: a JSFX plugin's embedded view in a strip: a plugin whose `@gfx` line asks for a size higher than wide is as wide as that, centered, as in a REAPER mixer strip; any other (a wide size or none, e.g. ReEQ) gets the strip's width and 60 points, at most 160, like REAPER's track panel; *Free scaling* (the height handle's menu or the effect's) lifts the limit: the strip's width for the first, any height up to 600 for the others (settings file: `mixer.jsfx_free_scaling`).
- Mixer: a JSFX plugin's embedded view in a strip gets a handle to change its height (30–600 points, kept per effect; it starts at the height the plugin's `@gfx` line asks for when that is higher than wide, else 60, and a double-click goes back to it), for plugins drawn as a whole channel strip that only showed their top (settings file: `mixer.jsfx_heights`; reset with the mixer's settings).
- README: building from a clone with `make` (clone, `make install`, the main make commands).
- README: installing with Homebrew (`brew install --cask lhpt2/tap/masterchain`), upgrading and removing it.
- Tools: `tag-releases.sh` also lists the six oldest tags, prints the tagger first and sets every tag anew with `RETAG=1` (e.g. after changing `git config user.email`).
- Tools: `tag-releases.sh` lists the commits under their new IDs (the history was rewritten so that all commits carry the GitHub account lhpt2).
- Docs: BUILDING.md explains the build times (whole-module release, two architectures) and the quicker builds for every edition; `make help` names them.
- Code: the minimal edition builds without the "code after 'return' will never be executed" warning in `ownStreamsCombination`.
- ROADMAP: the architecture section as it is after 9.0 (the modules, the rules in Core) and what's left.

## 9.0 – 2026-12-31

- Code: the app's views (menu, routing matrix, color settings) and the model get a mix's chain index from `ChainLayout.mixChain` instead of adding the engine's base themselves.
- Code: which chain index is whose – output pairs, mix sources, mixes, post-fader chains, before and after the fader – is `ChainLayout` in MasterChainCore (with the engine's bases), with tests; the model's chain functions ask it.
- Code: an output pair's name from its channels' names ("Main L", "Main R": "Main L/R") and swapping a mix's points on a pair are in MasterChainCore (`OutputNames`, `InputMix.RouteBit.mirrored`), with tests.
- Tests: a scene recall test compares the docked mix (a double optional) without a compiler warning.
- Code: taking a scene – what Recall Safe keeps of routing, volumes, bypass and auto gain, the mixer's choices (new applications, docked mix, polarity), the chains it takes along, effects this version can't run or doesn't know – is in MasterChainCore (`SceneRecall.swift`), with tests; the model loads and applies the result.
- Code: the mixes' routing rules – on all outputs or one, everything else in one mix at least, where new applications arrive (and which ones get routed), what new outputs show in the menu – are in MasterChainCore (`MixRouting.swift`), with tests; the model stores and plays the result.
- Code: the latency and delay arithmetic – ms and frames, an interface's latency at the engine's rate, which outputs are the delay reference, an output's latency and its parts – is in MasterChainCore (`DelayMath`, `OutputLatency`), with tests; the model asks Core Audio and shows the result.
- Code: marking strips in the mixer and spreading a change over the marked ones are in MasterChainCore (`StripRef`, `StripSelection` for ⌘/⇧-clicks, `StripChange` – what changed on a source, mix or output, and doing it on another one, each within its own range), with tests; the model reads the keys and stores the result.
- Code: the mixer groups' rules – finding a group member's strip, its fader in dB, setting faders with their links (each within its own range), what mute groups mute – are in MasterChainCore (`Faders`, `FaderStrip`, `OutputStripID`, `[MixerGroup].playing`), with tests; the model stores and plays the result.
- Code: how output pairs and mixes get their colors (chosen preset or color, automatic presets in turn or spread hues) is `PairColoring` in MasterChainCore, with tests; the model only turns its result into a color. First piece of moving logic out of `RouterModel` into tested functions.
- Code: the model imports CoreAudioKit where it asks Audio Units for their interfaces (in the app target, another file's import had covered it).
- Code: the EQ curves' names (`EQCurve.localizedName`) are the model's – its presets use them (MasterChainModel didn't build without).
- Code: the program logic is a module of its own, MasterChainModel – the model (`Model/`), the services (`System/`), the plugin hosts' nodes and presets (`Plugins/`) and `Features.swift`. The app target keeps only windows and views. What the app uses of it is `package`; two structs and one class got their initializers written out, `relaunch()` moved from the settings window into the model, the CLAP presets menu (a view) into the app. The key check looks at all of `Sources/`.
- Code: the model makes effect windows (JSFX graphics, EQ, Audio Unit, CLAP) and rack windows through `AppUI` (`makePluginWindow`, `makeRackWindow`) and knows them by `EffectWindow` and `RackWindow` (`Model/EffectWindow.swift`); a window says which plugin instance it shows (`shows`), so ones showing a replaced instance close as before. Parked Audio Unit interfaces are released through it too. The model needs none of the UI's types any more.
- Code: the JSFX graphics renderers are the app's (`Plugins/JSFXRenderers.swift`, held by `AppWindows`); the model asks `AppUI` for a slot's graphics size and to drop the renderers of removed slots (their windows close, as before).
- Code: remote control's window toggles ask `AppUI` too (whether the mixer, the settings or the overview window is open, and closing it).
- Code: the model opens the app's main windows (mixer, settings, overview, effects) and the menu bar menu through `AppUI` (`Model/AppUI.swift`); the app hands in its `AppWindows` at launch, which own them now. The model knows none of their types any more.
- Code: the AppKit helpers the model drives (the open/save/question dialogs, the volume HUD, middle-button scrolling) are with the services in `System/`; the colour panel's target is with the model's colours; the minimal title bars' key is in `Keys`. What the model still needs of the UI is its windows only.
- Code: the model's own data types out of the UI's files into `Model/` (the overview's columns and layouts, the rack interface modes and AU scaling, graphics load, pair colours, rack placement, the mixer window's tabs, the effects window's selection); the output faders' dB curve is `Volume.decibels(forLevel:)` / `level(forDecibels:)` in Core (with a test) instead of in the fader view. A step towards the model as a module of its own.
- Settings file: the interfaces and outputs left out of delay alignment are saved too (`audio.delay_compensation_not_aligned`, with the delays themselves – this Mac's, not in a scene); restoring the settings lost them before. Two other keys are bookkeeping of this Mac and stay out on purpose (how many output pairs were seen, whether MasterChain set the interfaces' own levels) – all three are in `Keys` now, which the key check sees.
- Code: views out of the model and the services – the rules' views to `Settings/AppRulesView.swift`, the marked strips' menu and modifier to `Mixer/StripSelection.swift`, the shortcut recorder to `Settings/ShortcutRecorder.swift`, opening the menu bar menu to `MenuBar/MenuBarMenu.swift`. `Model/` keeps the logic, `System/` only services.
- Code: Core Audio is a module of its own, MasterChainAudio (the router, the devices, the effect chains' engine, hardware volume, delays) – it needs nothing of the app's UI or model. What the app uses of it is `package`; `EffectNode` is `open`, for the plugin nodes in the app. The code map's generator knows the new modules.
- Code: the keys of three settings (glass windows, reduce graphics load, real-time mode) are with all the others in `Keys` now, instead of in `WindowGlass` and `GraphicsLoad` – the key check sees them too, and the audio part no longer needs the windows' code for one.
- Code: a module of its own, MasterChainFoundation, for what every part of the app uses (the settings' keys and storage, the app's folders, the log, following the model from AppKit code, the main thread) – the first step of splitting the app into modules. The files that use it import it.
- Tests: `make test` no longer hangs on macOS in the FFI's CLAP test (looking for an installed plugin waits for the main queue, which a test never serves; that part runs on Linux only).
- Code: the matrix's two kinds of cells for a mix into another share their look (greyed where it would loop, the tooltip).
- Code: the faders' curve and dB conversions in one place (`FaderCurve`, `Decibels` in MasterChainCore, with tests) instead of copies in the fader, the meters and remote control (which no longer reaches into a view for it); the two channel name fields share one field that saves as typed; the FFI's four copies of writing text into a C buffer are one function (with a test); the RPL parser reads its two kinds of preset libraries with one loop.
- Homebrew cask: `depends_on macos: :sonoma` (Homebrew deprecated the ">= :sonoma" form).
- Homebrew cask for a tap of its own (`packaging/homebrew/masterchain.rb`) and `Tools/update-cask.sh`, which sets its version and SHA-256 from `make dist`.
- `make dist`: the release downloads, build/dist/MasterChain-<version>.dmg (the app and a link to Applications) and .zip, universal, with SHA256SUMS.txt; `DIST_EDITIONS="full basic minimal"` for each edition.
- README: screenshots (overview, mixer, effects, matrix, menu bar), sized for the web.
- SECURITY.md (private reporting) and issue templates for bug reports and ideas.
- A LICENSE (MIT) for the modue plugin.

## 8.5.1 – 2026-12-30

- About: a link to MasterChain's Ko-fi page (as in .github/FUNDING.yml).

## 8.5 – 2026-12-30

- Build: the release is optimized for size (`SWIFT_OPT`, -Osize; still as a whole module), about 9 % faster from clean; `make SWIFT_OPT=` for -O.
- Build: the release makes its machine code on every core (`SWIFT_THREADS`, -num-threads), about 6 % faster from clean.
- A multichannel source in a stereo mix: "Into stereo" chooses which two channels it plays (Channels 1 + 2, 3 + 4, …) or mixes all down; "Only the first two channels" saved before is Channels 1 + 2.
- Versions 4.1 … 8.3 get release branches (`release/4.1` … `release/8.3`) with a commit setting their version in Info.plist (builds 39 … 50), Cargo.toml, Cargo.lock and config.mk; their tags point there (the commits they were set from said 4.0). 8.4 is build 51.

## 8.4 – 2026-12-30

- modue plugin 1.0.0 (`integrations/modue`): its first release, for MasterChain 8.4 and later.
- The overview overlay is on glass only with "Glass windows" on (Settings); without it, on the window's own background.
- `masterchain://` mixer, matrix, rules, graph and settings take `action=toggle`: the window closes if it shows that already; `masterchain://overview?action=toggle` opens or closes the overview window. The modue plugin's window buttons use it, so a second press closes the window.
- modue plugin: a double tap on a fader select button (or a double press on a select key) sets that fader to 0 dB; the motor fader follows.
- modue plugin: Slide's LEDs show when the fader stands at 0 dB (unity gain): the top lit LED, or all lit ones, in a colour of its own (white unless set; can be turned off). From MasterChain's feedback: a track's dB, an output's level as text.
- `Tools/tag-releases.sh` takes origin's tags over local ones that differ (it stopped with "would clobber existing tag").
- modue plugin: after choosing another fader, its mute and solo buttons and keys show that fader's state (they could show the last one's: the choice was read back from modue's store, which may still give the old value).
- modue plugin: touch buttons no longer keep showing the last state (a mute button lit for a fader that isn't muted after switching faders, or the other way round).
- modue plugin: a key for the master's mute (everything ticked for the volume keys).
- modue plugin: keys (Click and others) can mute or solo the chosen fader ("Mute of the chosen fader", "Solo of the chosen fader" in the switch list); their LEDs follow the choice.
- `masterchain://mixer?tab=mixer|matrix|effects|graph|rules` shows the mixer window at that tab (`masterchain://matrix`, `rules`, `graph` for short), and `masterchain://settings` the settings; the `masterchain` command-line tool has them too (`masterchain mixer matrix`, `masterchain overview show` …). The modue plugin has keys and touch buttons for them: MasterChain's windows and tabs, or any `masterchain://` command.
- modue plugin: the button for the chosen fader can be a mute, a solo, or both (left half mute, right half solo), each with its colour. Outputs and the master have no solo: for them the whole button mutes.
- modue plugin: the mute button for the chosen fader also comes two cells wide or two cells high, showing the name of the mix, output or source large with "Mute" over it.
- OSC: feedback goes to every track, not just the first 8; Settings → Remote control → OSC → "Feedback for tracks" limits it (for controllers with fewer channels). A pattern file's DEVICE_TRACK_COUNT still limits it too; MasterChain's own pattern file no longer sets one.
- modue plugin: the lists of faders and switches show the names MasterChain sends ("Track 2 · Mic", "Outputs 3/4 · Monitors").
- OSC: `/masterchain/volumekeys/volume` and `…/mute` control everything the volume keys change (output pairs and mixes ticked for them) as one fader – each moves by the same amount, so their balance stays – with feedback (the loudest level, muted if all are, their names). The modue plugin's master uses it.
- modue plugin: a mute button on One Touch for the fader Slide moves: it shows that mix's, output's or source's name, lights while it is muted, and a tap mutes or unmutes it.
- modue plugin: fader select keys (Click and other key modules, with their LEDs): a press makes Slide move that mix, output or fader; the chosen one's LEDs light in its colour, the others dimmed.
- OSC feedback: each fader's colour as "#RRGGBB" (`/masterchain/track/<n>/color`, `/masterchain/output/<n>/color`; a source has its mix's colour). The modue plugin draws its fader select buttons, and Slide's LEDs in "the fader's colour", in it.
- modue plugin: fader select buttons show and choose the fader set in their settings (they all showed the master), mute group and select buttons no longer answer each other's taps, buttons light up while touched, and Slide's LEDs follow the fader without further settings (they stayed dark).
- OSC: `/masterchain/refresh` sends all feedback again; the modue plugin asks for it when it starts and when a fader without a known level is chosen, so motor faders and LEDs show MasterChain's levels right away.
- modue plugin: no feedback is lost any more (its listeners overlap), and motor faders follow MasterChain within about half a second.
- modue plugin: mute group buttons and fader select buttons (what Slide moves) on One Touch's screen; Slide's LEDs light as high as the fader, coloured by level or in the fader's colour.
- Remote control: a level set by OSC or MIDI shows the volume overlay, as the volume keys do; it can be turned off in Settings → Remote control ("Show the volume overlay").
- modue control decks: a plugin for the modue app (`integrations/modue`) puts MasterChain's faders (tracks, outputs, master) on Slide (motor fader) and Spin, and mutes, solos, mute groups and the safety mute on keys with their LEDs. It talks to MasterChain's OSC remote control; with feedback on, motor faders and LEDs follow.
- OSC: mute groups by number, `/masterchain/group/<n>/mute` (and `…/toggle`), with feedback.
- JSFX always come with their graphics: the JSFX_GRAPHICS switch and Features.jsfxGraphics are gone. The browser marks plugins with "Graphics" or "Graphics only"; "Hide graphics-only JSFX" (off by default) stays, in the browser and in Settings.
- ChainLibraryTests follow the chain list as it is (same names with other contents shown with their folder) (CI).
- Build fixes (CI): Features.jsfxGraphics back (still used), `(any EffectWindow)?`, the mixer fader's body split up so it type-checks in time (and its 0 dB mark typed).
- EngineTests: meter variables no longer clash with the output masks (CI).
- settings.cson holds "MasterChain System as system output", the MasterChain devices' interface and the mixer's group bar; current.mcscene the minimal edition's mix (CI key check).
- Three editions: Minimal (as before), Basic (everything except CLAP, multichannel and the separate clock interface) and Full (everything); Graphics is gone. Build defaults, About window, install.sh (`--variant full|basic|minimal`, from `multichannel`), README and docs updated.
- .github/FUNDING.yml (Ko-fi) as in cson_edit.
- README banner with a dark-mode version (docs/masterchain_banner_dark.svg).
- README: the banner at the top; the same README on all branches (as on multichannel).
- README shows the app icon as logo.
- README restructured as a standard open-source project README; detailed and code-describing text moved to docs/USER_GUIDE.md, docs/HOW_IT_WORKS.md and docs/BUILDING.md.
- Versions 4.1 … 8.3 set from the history of the branch multichannel, strictly in order (sections here and in `Tools/tag-releases.sh`); a version this branch has no entries of is left out.

## 8.3 – 2026-12-17

- Build: single parts switch on or off at compile time for a smaller app – `make JSFX=0 AUDIO_UNITS=0 CLAP=0 OWN_STREAMS=0 MULTICHANNEL=0` (defaults from the edition, config.mk). The Rust library gets matching cargo features (`jsfx`, `clap`, `own-streams`; ysfx is then neither fetched nor linked); without multichannel every mix plays as stereo and its strips, channel matrix and options are gone.

- Minimal edition: always plays through the Core Audio aggregate (no own streams per interface, no setting for them).

- Minimal edition: Audio settings without channel names and without making, counting or placing MasterChain devices (only “MasterChain System” for the system output stays).

- Minimal edition: settings only General, Audio and Advanced (search too); no overview shortcut, no launch scene.

- Minimal edition: gains it has no control for are ignored when loading – the full version's mix level, pan, mute and solo, input gains, and the sources' and mixes' chains (only the outputs' chains play) – so nothing plays quieter all of a sudden.

- Minimal edition: the effects window is back (menu bar button, output headers, each effect's button); adding an effect there adds the built-in EQ, the only one it has.

- Minimal edition: builds again (single views' state was left out of it, `addEQ` lost its `@discardableResult`).

- Edition `minimal` (`make EDITION=minimal`): only the menu bar – everything that plays as one fixed stereo sum onto the outputs, the built-in EQ (per output, in its own window) as the only effect; no mixes, mixer, overview, effects window, graph or matrix. Its routing is kept apart from the other editions' mixes.

## 8.2 – 2026-12-17

- Multichannel: routing a mix's left and right onto a pair leaves its other channels' points there as they are.

- Multichannel: a mix's channels from 3 on go into another mix's same channels only with linked channels ("Link stereo pairs" is now "Link channels"); unlinked, only the points clicked.

- Multichannel: a mix's channel popover (mixer) also routes its channels into the other mixes' channels.

- Multichannel: every channel of a mix plays into any channel of other mixes (routing window: a column per channel of the target mix, a row per channel 3+); by default channel 3 on goes onto the same channel there.

- Multichannel: a stereo strip that becomes a multichannel one keeps its chain on channel 1 and gets a copy on channel 2 (if channel 2 had none); back to stereo, channel 1's chain plays.

- Multichannel: a mix can have a stereo output (its context menu): its multichannel sources then come in as normal two-channel strips, mixed down (center and surrounds at -3 dB, LFE left out) or with only their first two channels (the source's context menu).

## 8.1 – 2026-12-17

- Mixer: clicking anywhere on a strip marks it – sources, channel columns, mixes and outputs; ⌘ adds, ⇧ a range, a multichannel source's head marks all its columns. Fader (by the same dB), mute, solo, pan and mono act on all marked; their context menus then offer mute/unmute all, all faders to 0 dB, a linked-fader or mute group of them and unmark.

- Mixer: strips (and the channel columns of multichannel sources) can be marked by clicking their head – ⌘-click adds, ⇧-click a range; moving a marked fader moves the others by the same dB, mute, solo and pan follow.

- Mixer: a multichannel source's context menu links all its faders (moving one sets all to its level) and all its mutes.

- Mixer: the mute buttons of a multichannel source's columns turn red while muted, like all other mute buttons.

- Mixer: a multichannel source's strip is as wide as its channel columns need (84 pt each), they share it evenly and no longer overlap; its width can still be dragged.

- Own streams: a restart of the audio (settings, capture source, tap changes) keeps the interfaces' streams playing – they fade out briefly and in again instead of stopping and starting; only another combination or engine rate makes them anew.

- Mixer: moving a source to another mix, reordering mixes or a linked fader no longer drops what the app keeps of mixes and sources beyond the core's fields (the core hands unknown fields back as they came).

- Mixer: a plain click on a strip leaves only it marked (the others' marks go).

- Mixer: a click on an empty spot of a strip marks it too (before only on its controls).

- Build fix: an output strip's ID can be had off the main actor (strip marking).

- Mixer: clicking anywhere on a strip marks it – sources, mixes and outputs; ⌘ adds, ⇧ a range. Fader (by the same dB), mute, solo, pan and mono act on all marked; their context menus then offer mute/unmute all, all faders to 0 dB, a linked-fader or mute group of them and unmark.

## 8.0 – 2026-12-17

- Mixer: a multichannel source is one strip with a column per channel (one icon over them; each column its own chain, mute, fader, meter) and, below each fader, the mix channel it plays on. Up to 6 channels are shown unless sound plays on more.

- Mixer: a source of more than two channels shows only its channel strips (no strip of its own); its channels and removal are in their context menu.

- Mixer: a source of more than two channels gets a strip per channel after its own – each with its chain, mute, fader (after the source's) and meter.

- Surround sources: an application that plays alone to a device of more than two channels (e.g. REAPER on BlackHole) is tapped on that device – all its channels, not a stereo mixdown. An application's or device's channels can be chosen in its strip (“n ch” menu: as it plays, or 2–16).

- Routing window: a surround mix gets a row for each of its further channels (C, LFE, Ls, Rs …), each onto any output channels; stereo mixes keep their two rows.

- Mixer: a mix's channel matrix (grid button next to its outputs) – each of its channels (L R C LFE Ls Rs … for surround) onto any output channels.

- Surround mixes: an application with more than two channels (as its tap has them) gets a strip per channel in its mixes, each with a chain of its own (the mixer's “n ch” menu); a mix gets as many channels as its widest source and runs as lanes – per pair of channels or, with “Chains on each channel alone” (mix menu), per channel. Each mix channel plays on its own output channels. Still to come: the mix's chains on every lane (now only on its first two channels), a matrix for the channels.

- Mixes route per channel: each channel of a mix plays on any output channels (saved as `outputs`; earlier routing of mixes is not read back – set it again). The engine takes every channel of a captured application (up to 16) and up to 64 mix lanes – groundwork for surround mixes.

## 7.1 – 2026-12-17

- Interfaces with their own clock are now on by default (no longer experimental); turning it off falls back to the one aggregate device.

- Own streams: an interface changing its sample rate, buffer size or channels while running gets its stream made anew (each stream watches its interface); the engine plays on. A buffer larger than the fill has room for makes all streams anew with the larger fill. Latencies are measured again.

- Own streams: new device “MasterChain System” (always made, not removable, not a source of its own). With “System output on MasterChain System while running” (default on, Settings → Audio, with the reason explained) it becomes the system output while MasterChain runs: unplugging an interface no longer changes the system output, the taps never have to follow. The one before comes back on quit or when it is turned off.

- Own streams: when the system output changes anyway, only the captured applications' taps follow it (dormant and spare ones when taken over) – fewer reconfigurations of the taps' aggregate, fewer dropouts.

- Own streams: a system output with another channel count (4-channel interface unplugged, 2-channel device instead) no longer restarts audio – the taps' new widths are taken over live.

- Own streams: the system output changing (unplugged) no longer sets audio up anew – the taps follow it live; only if Core Audio refuses or a tap's channel count changes is audio restarted.

- Own streams: Settings → Audio shows each interface's inputs too (latency, waiting, ppm, dropouts).

- Own streams (phase 4): the interfaces' inputs play into the engine through a clock bridge each (interface clock → engine clock), with the same fill as the outputs; a missing interface's inputs are silent. Fixed a build error (name clash of `output` in the IOProc).

- Audio output behind one interface (`AudioOutput`): the aggregate device (`AggregateOutput`) or each interface on its own clock (`StreamsOutput`); the router and the model have no special cases for the own streams any more.

- Own clock per interface (phase 5): safety margin to choose (“Safe” / “Low latency”: 1 instead of 4 ms reserve, no minimum buffer); the status shows each interface's whole latency and marks the fallback; the measured latencies (suggestion of the delay alignment) apply to the interfaces with a stream, the fallback too, and are measured again when one comes or goes.

- Own clock per interface: when no interface of the combination is there, the fallback interface (else the system output) plays everything through a stream of its own – without a restart, at launch too; when one comes back, the fallback goes again.

- Own clock per interface (phase 3): when an interface of the combination comes or goes, MasterChain no longer restarts – only its own stream is set up or taken down, the others play on without interruption. The engine keeps running without any interface too; they play again as soon as they are back.

- Settings → Audio: the device the MasterChain devices are made on can be chosen (they have its output channels – one with enough for surround, e.g. BlackHole 16ch).

- Menu bar: notices (errors, the safety mute, the aggregate warning, a clipped output) at the top under the title instead of at the bottom.

- “MasterChain System” as system output: no more silence – a tap on it (an aggregate device) delivers nothing, so the stereo mix takes the global tap without the processes that play elsewhere (checked every two seconds), and the applications' taps take what they play wherever.

- “MasterChain System” as system output: silence fixed – the tap is made on it directly (not on the system output read a moment too early), and capturing all interfaces no longer leaves out what plays to it.

- The “system output is an aggregate device” warning offers “MasterChain System” as the system output when that setting is on.

- No “system output is an aggregate device” warning for “MasterChain System” (or another MasterChain device): their tap delivers.

- New device “MasterChain System” (always made, not removable, not a source of its own). With “System output on MasterChain System while running” (default on, Settings → Audio, the reason explained there) it becomes the system output while MasterChain runs: unplugging an interface no longer changes the system output, so audio isn't set up anew for it. The one before comes back on quit or when it is turned off.

- Audio output behind one interface (`AudioOutput`, `AggregateOutput`): the same as on the branch with own streams, for compatibility.

## 7.0 – 2026-12-17

- Overview: the “Windows” menu is a small toolbar with a symbol per window (the name as a tooltip).

- Overview: the plugins are a panel like the mixer and matrix too, and there is the place “top”: each of the three at the top, left, right, bottom or off; several in one place stand side by side with handles between them. Default: plugins at the top, mixer at the bottom. The built-in views show the plugins at the top when they can't be seen anywhere.

- Overview: when the mixer and matrix are in the same place, a handle between them divides the place (double-click: half and half); the division is remembered per place.

- Overview: the mixer and the routing matrix can each be shown on the left, right or bottom (“…” menu); sharing a place, they stand side by side, the one set last on the right. Each side has its own draggable size; without plugins and with nothing at the bottom, the sides share the window. The layout is a value (`OverviewLayout`) that views and scenes save along (older views can no longer be loaded).

- Overview: the built-in views always show the plugins; saved views restore plugins, mixer and matrix as they were saved (views saved before this version can no longer be loaded).

- Overview: when only one of plugins, mixer and matrix is shown, it takes the whole window (the matrix alone too).

- Overview: in the top left corner there is a window bar – handle for moving, views, windows and “…” – always there, with the matrix on the left or without plugins too.

- Overview: the plugin views can be hidden like the mixer and matrix (“…” → Plugins); the mixer then takes the place, the bar with the menus stays (without the title “Plugins” and its note). Views remember it.

- Overview: adding a column/row, mixer and routing matrix are now in a “…” menu (as in the mixer); next to it only views and windows remain.

- Overview: saved views (and scenes) also remember whether and where the routing matrix is and how wide it is.

- Overview: the routing matrix can be shown on the left or right (choice at the top next to “Mixer”); it shares the place with the plugins and mixer, its width is dragged at the edge (double-click: default width).

## 6.1 – 2026-12-17

- Menu bar: an output card's tooltip is only on its name and its matrix; the volume controls (link symbol, buttons) show their own tooltips again.

- Menu bar: the note on linked faders is below the volume settings (volume keys, speaker buttons), and linked outputs carry a link symbol; the note is now blue instead of orange (in the settings too).

- Volume keys and speaker buttons now move the fader links of the outputs they move too (before only for mixes); with “Speaker buttons” in the menu, a link symbol shows that faders are linked.

- Settings: the note on linked faders shows at “Always use MasterChain's own output volume” too (a speaker's own buttons move the output fader and so its links).

- Settings: the volume keys and the MIDI controllers show a note when faders are linked (they move their links along).

- Mixer: the groups bar can be shown without groups too (you then add them there with “+”).

- Mixer: the groups bar appears only when there are mute groups or fader links (then on by default); only then is its switch in the … menu too.

- Mixer: groups bar on the right (… menu → “Show the groups bar”): mute groups as toggle buttons, the fader links below; each group has a menu to take in or release strips (mixes, sources below their mix, outputs), to rename and to delete it.

- Matrix (groups): outputs show only with their channel numbers, the name as a tooltip.

- Matrix: truncated names (mixes, outputs, sources) show the whole name on hover.

- Matrix (groups): a mix's sources are in a popover below the mix (sources × groups), so the matrix stays narrow; in brackets: how many of them are in a group.

- Matrix: mute groups and fader links show all fader strips (mixes, their sources, outputs), not only the mixes.

- Menu bar: the clip warning only comes from the outputs (only there does it distort; inside, the engine calculates in floating point). The mixes' clip lamps in the mixer stay.

- Mixer: mixes, sources and outputs share the same code for groups (resolving fader strips, badges).

- Mixer: source strips (a source in a mix) can be in mute groups and fader links too (context menu “Groups”); so mixes, sources and outputs mix freely.

- Mixer: outputs can be in mute groups and fader links (output strip's context menu → Groups). A mute group mutes its outputs too; linked faders follow each other across mixes and outputs in dB (each in its range, outputs at most 0 dB).

- Delay compensation: the latency of an interface at another sample rate (Bluetooth 44.1 kHz) is converted to engine frames for the alignment.

- Tool: `cargo run --release -p masterchain-ysfx --example bench_meter -- <file.jsfx>` measures what a JSFX costs per block (average and peaks).

- Load display: average and peak (“Ø 12 · peak 45 %”), no longer only the longest cycle of the last second.

- Delay compensation: next to the delay, the value last calculated shows too (“215.0 aligned + 35.0 by hand”).

- Delay compensation: next to an interface's delay, your correction by hand since the last alignment shows (e.g. “+35.0 ms by hand”).

- Delay compensation: “Align to the slowest interface” remembers what it set. What you change by hand afterwards (say, because a Bluetooth speaker reports too little latency) stays as a correction and is added again at the next alignment.

- Mixer: outputs can be in mute groups and fader links (output strip's context menu → Groups). A mute group mutes its outputs too; linked faders follow each other across mixes and outputs in dB (each in its range, outputs at most 0 dB).

- Delay compensation: the latency of an interface at another sample rate (Bluetooth 44.1 kHz) is converted to engine frames for the alignment.

## 6.0 – 2026-12-16

- Own clock per interface, CPU: only the channels of an interface something plays on go through the clock bridge (BlackHole 16ch: not 16 channels of resampling), and at the same sample rate it calculates cubic instead of sinc.

- Clock bridge: target fill = engine buffer + largest interface buffer + reserve for the fade out + 4 ms (before two buffers – too little: with 11 ms buffers it kept running empty and the controller got out of step).

- Clock bridge: after a dropout the controller starts anew, and at its limit its integral part grows no further (it stayed stuck at +2000 ppm otherwise and kept running empty).

- Own clock per interface: the clock bridges read the tap aggregate's time, which isn't valid there – the controller was always at its limit (+2000 ppm) and ran empty (dropouts). Now the same clock on both sides (`mach_absolute_time`).

- Own clock per interface: the settings show per interface how much waits in its clock bridge (and is to be kept), its buffer, the drift correction and the dropouts.

- Own clock per interface: the automatic delay alignment includes each interface's own buffer and converts the latency of an interface at another sample rate (Bluetooth 44.1 kHz) to engine frames.

- Own clock per interface: an interface that starts later or hangs (Bluetooth) no longer keeps the sound that piled up as extra latency – the clock bridge jumps (silently, with fade out/in) to its target fill.

- Own clock per interface: all clock bridges keep the same fill (the same latency), so the delay compensation aligns the interfaces as with the aggregate.

- Own aggregate, phase 2 (experimental, Settings → Audio “Interfaces with their own clock”): the engine runs on an aggregate of taps only, each combined interface plays through an IOProc of its own and a clock bridge (resampler, follows the drift). Interface inputs aren't available in this mode yet.

- Own aggregate, phase 1: `clockbridge` in the engine – ring and adaptive resampler (rubato) with PI control on the fill, rate conversion, fade out/in on underrun; tests for ±200 ppm drift and 44.1↔48 kHz.

## 5.2 – 2026-12-16

- Own aggregate, phase 0: test program `Tools/own-aggregate-probe` (a tap aggregate as the clock, an IOProc per interface); resampler research in the concept (rubato).

- MasterChain devices that no longer exist (removed, or deleted in Audio MIDI Setup) no longer show in the mixer, matrix and graph. A device removed in the mixer leaves the mixes too.

- Build: `make` builds the release (optimized as a whole module); `make debug` the quick incremental debug build, also combined: `make debug install`, `make debug run`. A release optimized per file (in parallel, 54 s instead of 1:43 from clean) still with `make SWIFT_WMO=0`.

- Build time: stored properties of `RouterModel` (audioState, effectState, …) with an explicit type – without it their initializer was type-checked again in every file that uses them (the slowest expressions of the build, 100–170 ms each, many times). Gain staging toggle in the effects window without a slow `Bindable` expression.

- Build time: the two slowest-compiling views split up (overview: the column menu as a property of its own; effects window: the sidebar's header and effect list). `make timing` now lists the slow expressions with file and line (LLVM diagnostic style, without color codes).

- Code: CLAP windows build on `PluginWindowController` (window, title bar, closing, gain staging as with AU/JSFX/EQ) and their content on `GainStagingFrameView` – no copy of their own any more. The gain staging bars now have their dividers in the CLAP window too.

- Build: changes in the `clap` crate now rebuild the Rust library (it was missing from `RUST_DIRS`; the app could be linked with stale CLAP code).

- Code: display settings from scenes and settings scenes through one function (`applyDisplay`); toggling a mix's output in mixer menus through `toggleMix`.

- Matrix: a button on the mix row (L) that puts the mix on all outputs (again: on none).

- UI performance: one shared clock (`MeterClock`) for all meters and live values in the mixer, effects window and gain staging instead of a TimelineView per display; runs only while such displays are visible and pauses when no window can be seen.

- UI performance: level caches (source and channel peaks, channel RMS) no longer observed – the meters wrote them while drawing and so triggered redrawing all meters. Channel RMS read once per frame instead of per strip. The engine's source index cached instead of recalculating all mixes per meter and frame. Loopback check (Core Audio) no longer at every fader step, but at most once a second and when devices/audio start; the observed value is only set when it changes. `mixesChanged` calculates the engine mixes once instead of three times.

- Mixer slow (the whole Mac): the strips wrote observed state while drawing (last heard, running processes) and so kept triggering new drawing – no longer observed now. Core Audio queries (playing processes, MasterChain devices) run in the background instead of every 2 s on the main thread. The tooltips of the level/LUFS displays are no longer set anew 10× a second.

- Routing: “All outputs” in the outputs menu at the bottom of the mix strip sets the mix's checkmarks/matrix points on all outputs (again: on none). No state of its own; the matrix and menus simply show the points set.

- Mixer: plugin views in the strips are closed by default (only those opened explicitly stay open); on/off per strip in the strip's … menu, for all in the mixer's … menu. Less load with the mixer open.

- Glass windows: a semi-opaque background in the window color under the glass, so text stays readable over light backgrounds too.

## 5.1 – 2026-12-15

- Menu bar: chosen mixes under the outputs – mute, fader, the outputs they play on, whether the
  volume keys change them (2 dB a step, 0.5 dB with ⌥⇧).

- Menu bar: "Speaker buttons" – what a speaker's or headphones' own volume buttons change besides
  the outputs on it: nothing else, what the volume keys change, or chosen outputs and mixes (by
  the same step).

- Volume keys: where each key came from is logged to ~/Library/Logs/MasterChain/volume-keys.log
  (for now), to tell a speaker's own buttons from keyboards, remotes and apps.

- Interfaces' own volume: turned on the hardware (or with the system's volume), the faders of
  the outputs on it follow (level and mute).

- Interfaces' own volume: where a channel has no level of its own, the interface's main level
  is set (Bluetooth speakers and headphones often have only that); an interface that comes
  (back) gets its level right away.

- Settings → Audio: "Reload interfaces" reads the list of audio interfaces again, as "Refresh
  devices" in the menu bar does (now the same, combined interfaces included).

- Interfaces with a single output channel are listed (Bluetooth speakers, headsets while their
  microphone is in use); before, only ones with two or more were.

- Menu bar effects: "Pre" and "Post" buttons show or hide all outputs' pre-fader or post-fader
  chains at once.

## 5.0 – 2026-12-15

- CLAP interfaces in the effects window, rack and mixer: put in once their place is on screen;
  OpenGL plugins (e.g. Dragonfly) are shown at their own size (scrolling if wider), as AppKit
  can't scale them – put in again unscaled the first time, so they are right on first load.

- CLAP windows on the Mac: the plugin's interface is put in once more when the window is on
  screen (and plugins are told their scale is 1, as sizes are points), so OpenGL plugins (DPF,
  e.g. Dragonfly) no longer draw twice as large as their window, showing only a corner.

- Plugins found in several folders: a JSFX at the same place in several search folders shows
  once if the files are the same, else each, with its search folder's name after the name from
  the second on ("Comp — REAPER"). A CLAP plugin installed twice (same ID) shows once: the one
  in the earlier search folder, which is the one loaded.

- Chain and preset folders in Settings → Chains & presets: an ordered list each – REAPER's
  folder (first, when REAPER is installed), MasterChain's own (always made) and folders you add;
  move them up/down, files are saved in the first usable one and read from all. The same name in
  several folders shows once if the content is the same, else with the folder's name after it
  ("Name — REAPER"). Replaces the "save in REAPER's folder" toggles and "More chain folders".

- MasterChain's own CLAP preset format (CSON `.clappreset` files in `presets/clap/<id>/`) is gone:
  CLAP presets are only REAPER's (`clap-<id>.ini`, raw-state `.clappreset`, `.rpl`).

- Audio Unit and CLAP presets in REAPER's own formats: saved to REAPER's preset files
  (`presets/au-<maker>_<name>.ini`, `presets/clap-<id>.ini`) so REAPER and MasterChain share
  them; import `.aupreset`, `.clappreset` (REAPER's raw plugin state) and REAPER preset libraries
  (`.rpl`); export a preset as `.aupreset`/`.clappreset` or all as a `.rpl`. Earlier `.aupreset`
  and MasterChain `.clappreset` files are still listed. Tested against files REAPER wrote,
  including a REAPER `.RfxChain` with JSFX, AU and CLAP states.

- Audio Unit and CLAP presets: “Import preset…” and “Export preset…” in their Presets menus. Export writes the current settings as one file anywhere (`.aupreset`; `.clappreset` with the plugin's state inside); import takes such a file from anywhere into your presets of the plugin and applies it (a preset of another plugin is refused).

- More chain folders (Settings → Chains & presets): chains (.RfxChain) in folders added there are listed too, besides MasterChain's and REAPER's.

- Chains menu: “Load from file…” and “Append from file…” load a chain file from anywhere on the disk.

- Chain files keep all of a JSFX's sliders (up to 256, as the engine runs them), not only the first 64: written and read as REAPER does it (sliders 1–64, the preset name, then 65–256).

- Saved chains keep JSFX plugins' own data (`@serialize`, where plugins like ReEQ keep their settings): it was left out of chain files (and of scenes' chains), so such plugins came back at their defaults. Kept in MasterChain's block of the `.RfxChain` (REAPER itself still gets the slider values).

## 4.1 – 2026-12-09

- Tools/set-version.sh VERSION [BUILD]: sets the version in config.mk, Cargo.toml, Cargo.lock, Info.plist (build one up) and turns "## Unreleased" in the CHANGELOG into the new version.

- tag-releases.sh sets a tag on the latest commit of its branch release/<version> when that branch exists.

- tag-releases.sh moves a tag that points at another commit than listed (deletes it locally and on origin, sets it anew).

- Release branches release/3.5 … release/4.0 with a commit that sets the version (Cargo.toml, Cargo.lock, Info.plist, config.mk; builds 27–38); tag-releases.sh puts v3.5 … v4.0 on them. Main line: Info.plist and config.mk at 4.0, build 38.

- Menu outputs: the name above a pair's row without its numbers again (they stand right below it).

- Saving a chain or a preset offers the name of the one last loaded (or saved) there, so it can be saved over or under a changed name.

- Docs: `docs/ARCHITECTURE.md` (parts, module tree, boundaries, start-up, threads, where Core Audio's audio comes in and goes out, where to change what) and `docs/CODE_MAP.md`, every source file by module, generated by `scripts/gen_code_map.py`.

- Linux: Backup… (in the bar) packs settings, scenes, chains, presets and the JSFX and CLAP effects they use (Linux builds) into one `.tar.xz` in the Mac's layout, and restores one – the Mac's too (its scenes, chains, presets and JSFX). The Mac leaves a Linux backup's CLAP builds out when restoring.

- Mixer: mixes fold – the chevron in a mix's strip (or its context menu) hides its sources' strips, only the mix's own shows; the … menu folds or unfolds all. Kept with the mixer's layout.

## 4.0 – 2026-12-09

- Code only for files of earlier versions removed: the converter `masterchain-convert` (and `make convert`), renaming the old scene folders, taking over channel names given by number, the converter's note for an older settings.cson (another format is now just named).

## 3.15 – 2026-12-09

- Scenes can crossfade (Settings → Scenes → Crossfade): levels move to the scene's, chains and routing switch under a short dip of the outputs. A fader touched during the fade stops it.

## 3.14 – 2026-12-09

- Code: what undo keeps (`SetupSnapshot`: the setup, which part changed, without the plugins' own states) is in MasterChainCore, with tests.
- Code: the meters' fall (20 dB/s) is a service of its own in MasterChainCore (`FallingMeters`), with tests.
- Code: EQ profiles (`RouterModel_EQ`) and the settings as a scene (`RouterModel_SettingsScene`) in files of their own.
- Code: `RouterModel_Outputs` split: volume keys, starting and stopping audio, and the combined interfaces in files of their own.
- Code: the saved chains' folders are a service of their own in MasterChainCore (`ChainLibrary`), with tests.
- Code: the scene files (listing, by name, where one goes, settings-only) are a service of their own in MasterChainCore (`SceneLibrary`), with tests.
- Code: `StereoRouter.swift` split: the audio thread's rendering (`StereoRouter_Render`) and `ChannelMaps` in files of their own.
- Code: the four places that laid the taps out again a moment later share `relayoutTapsSoon`.
- Code: the Audio Unit part of `RouterModel_Plugins` is a file of its own (`RouterModel_AudioUnits`).
- Code: `RouterModel_Mixer` split: the mixes' routing, order, new applications and defaults (`RouterModel_MixRouting`), gain stages (`RouterModel_GainStages`).
- Code: application rules (`AppRule`: which are left out, which mix an application joins) are in MasterChainCore, with tests.
- Code: mute groups and fader links (`MixerGroup`) are in MasterChainCore, with tests.

## 3.13 – 2026-12-09

- Code: the combined interfaces' data and rules (channels, clock order, UID moves) are in MasterChainCore, with tests; Core Audio and storage stay in the app.
- Code: when to switch to the fallback interface and back, and when to retry a failed start, is decided in MasterChainCore (`Failover`), with tests.
- Code: the delay compensation's arithmetic (latest output as reference, interfaces aligned) is in MasterChainCore (`DelayMath`), with tests.
- Muting the applications while audio starts waits until MasterChain has its permissions (audio recording, and the microphone where inputs play): their dialogs no longer come up while the Mac is silent.
- Audio waiting for Core Audio to settle before it starts shows as starting (phase `waiting`).
- Code: start, stop and restart set `AudioPhase` directly; `isRunning`/`isStarting` only read it.
- Code: where audio is (stopped, starting, running, restarting) is one state, `AudioPhase`, logged on each change; the behavior is the same.

## 3.12 – 2026-12-09

- Code: the model builds no panels or alerts any more: folders, applications, JSFX files, confirmations, names and scene parts are asked through `Dialogs`.
- Code: file panels and choices go through `Dialogs` (scenes, REAPER, preset libraries so far) instead of being built in the model.
- Code: how a scene's mixer merges with Recall Safe mixes and input gains, and scenes without Audio Unit states, are in MasterChainCore, with tests.
- Code: which parts of a scene a load applies is decided in MasterChainCore (`partsToLoad`), with tests.
- Code: `NewItemDefaults` and `MenuEffectsMode` live in MasterChainCore now, with tests.
- Code: every settings access goes through `Stored.defaults` (one place, replaceable in tests).
- Fixed: the effects tab now also shows the source touched last in the mixer, not only the last mix.
- Code: settings in the user defaults can be declared typed (`@Default(key, fallback)`); the first get/set pairs use it.

- Fixed: mute groups and fader links, Recall Safe, “Show idle sources”, the combined interfaces' “Then add” and the scenes' “no audio restart” choice were in no settings file or scene. A CI check (scripts/check_setting_keys.py) now fails on a key without its place.
- Code: the defaults for new mixes and outputs are typed (`NewItemDefaults`, over the same stored table), and “Then add” is an enum.

- Code: the faders with their meters (output, mix, source), the outputs' mute/mono/limiter row and the mixes' and sources' pan and mute/solo rows are one component each (`Mixer/StripControls.swift`), shared by the mixer's strips and the effects window (which so gets the mute groups' buttons and the sources' fader link too); the matrices share one cell and column title; an interface's channels are appended in one place; `outputPair(ofChain:)`; the defaults' pickers share one binding.

## 3.11 – 2026-12-09

- Effects window: a source's fader is the mixer's again – its level in the mix (with its meters) – and its input gain (knob, Ø) is the chain's fixed first entry.

- Fixed: in the effects window the meters next to the fader didn't line up with its dB scale (aligned at the top instead of the bottom as in the mixer).

- Fixed: applying changed combined interfaces let the applications play past MasterChain for a moment – they are silenced from before the device is made anew (with “Silence applications while audio starts”). The silence now really holds: its tap is read by a private aggregate device (Core Audio mutes only while a tap is read).

- Scenes: “Load without audio restart” loads a scene without what would set audio up anew or restart MasterChain (another capture, outputs put on other interfaces, the other settings). Also a box in “Load parts…”.

- Settings → Audio: Combined interfaces and the combined device's channels right after Interface.

- Combined interfaces: when an interface is added, its outputs, inputs or both can be put at the end of MasterChain's channels right away (“Then add”; default: nothing).

## 3.10 – 2026-12-09

- Settings: Rules/Defaults shown as in the mixer window (no longer squeezed into a form).

- Mixer window: named after the tab it shows (Mixer, Matrix, Effects, Graph, Rules).

- Mixer: the context menus of mixes and outputs have “Effects…”, “Single view…” and “Post-fader effects…” (each in a window of its own), like the sources'.

- Mixer window: an Effects tab between Matrix and Graph with the effects editor. It shows the mix touched last in the mixer; a strip's effects button switches to it with that chain. “Effects…” in a strip's context menu still opens the effects window of its own. Its “+” and “Replace…” open the effects window with the plugin browser.

## 3.9 – 2026-12-09

- Settings, the menu bar's setup menu, the mixer's … menu and the overview: “Rules/Defaults” (found by “defaults” in the settings too).

- Rules: one place for the defaults, “Defaults for new …”: new applications (the mixes they go to, their chain, where they are captured), new mixes (chain), new outputs (chains, limiter, menu bar). The other places (matrix, mixer, settings) stay and set the same.

- Rules: how the menu bar's effects show a new output (compact, list, one plugin) and which of its chains (pre, post, both, nothing); saved in scenes with the default chains.

- Routing matrix: the output routing shows the mixes as targets too, in the same matrix after the output channels: a mix's left and right into another mix's left and right, each point on its own (like the outputs'; stereo-linked unless “Unlink stereo pairs”), loops left out. Nested mixes are routed per channel now (engine: four bits per target mix).

- Rules: a default brickwall limiter for new outputs (next to their default chains; saved in scenes with them).

- Routing matrix: a matrix for the mute groups and one for the fader links (groups down, mixes across; add, rename, delete groups there).

- Mixes: every mix has a post-fader chain (after its gain and balance, before its meters and before it plays anywhere), like the outputs'. The Post button in the mix strip and the Pre/Post toggle in the effects window open it; it is saved in scenes.

- Rules: default chains – a saved chain a new mix gets when it is made, and a new output (its
  chain and its post-fader chain) when it is there for the first time; kept in scenes.
- Settings: "Rules" in the sidebar – the rules for applications and the outputs' default chains,
  as in the mixer window's Rules tab.
- Nested mixes: a mix plays into other mixes like a bus (its outputs menu, "Into mixes") – after
  its fader, before their chains; on outputs too, or only there. No circles (a mix that plays into
  this one can't be chosen).

## 3.8 – 2026-12-09

- Meters go on over their fader's top (same curve), up to their own top; the outputs' faders are
  scaled up to +1 dB for that (their level still stops at 0 dB).
- Meters in the channel strips (mixer, effects window) on their fader's dB scale: a level sits at
  the fader's mark for that value.
- Mixer (… menu): "Show idle sources" – off, applications in a mix that play nothing are hidden
  until they play (as "Show idle MasterChain devices" does for the devices).
- Mixer: "Show unassigned sources" next to the MasterChain devices (while applications playing or
  MasterChain devices are in no mix) switches to the matrix and marks them (for a few seconds).
- Mute groups and linked faders of mixes (a mix's context menu → Groups): a mute group adds a
  button to each of its mixes' strips that mutes them all; linked faders move together, all at
  the same value (a mix joining a link takes its value). A link icon marks linked mixes.
- Recall Safe for outputs and mixes (their context menu; a lock in the strip's header): loading
  a scene leaves them as they are – an output's routing, volume and chain, a mix with its
  sources, levels and chains. A scene that captures from another device says that audio was set
  up anew.
- A/B with JSFX plugins: takes the plugin as it is (what was changed in its own interface, and
  its `@serialize` data – e.g. ReEQ's bands), not only the sliders last saved in the slot.

## 3.7 – 2026-12-08

- Menu effects: each output chooses its own view (compact, list, one plugin) in its row; the
  choice above sets it for all. Kept in scenes with the display part.
- Scenes with the display part keep the menu's effects view in full: the effect shown per
  output and which outputs it shows (besides the view itself).
- Effects window: Pre/Post next to the gain staging button switches between an output's chain
  and its post-fader chain; an effect's context menu moves or duplicates it into the post-fader chain (and
  back), and "Move to" / "Duplicate to" offer the outputs' post-fader chains.
- Applications are muted while audio (re)starts, so nothing plays past MasterChain unprocessed
  (at most 20 s). Settings → Audio → Operating safety: "Silence applications while audio
  starts" (off: as before).
- Combined interfaces: with none of them there, all MasterChain outputs play on the stand-in
  interface (the fallback chosen in Settings → Audio, else the system output) in turn – output
  1 on its channel 1, 2 on 2, …, then again from its first channel, added up.

## 3.6 – 2026-12-08

- Brickwall limiter per output (optional): "Lim" next to "Mono" in the mixer chooses its
  ceiling (0 to -12 dBFS); after the volume and before the post-fader chain (Settings → Audio →
  Operating safety: after it, last), no sample goes over it.
- Effects window: under the chain's name, a menu of what plays into it (an output's mixes, a
  mix's sources); left of the chain list, down to the window's bottom, the fader of whose chain
  it is (output volume, mix volume, source input gain) with its meters and controls, as in
  the mixer: mute, mono and limiter (outputs), pan, mute and solo (mixes; sources in the first
  mix that has them).
- Sources' meters with RMS and loudness (LUFS), optional (Settings → Mixer); measured only
  while on.
- Menu effects: a menu chooses which outputs' effects are shown, pre- and post-fader apart; the effect shown per output
  (one-plugin view) stays chosen also when the chain was loaded anew.
- Outputs show their numbers before their names everywhere ("3/4 Monitor") – also the plugin
  windows' bar, the menu's effects and outputs, the matrix, the effects window – shortened with
  "…" where there's little room.
- Post-fader effects per output: a chain after the volume (a meter, say), opened with "Post"
  under the output's fader; where the interface sets the level itself, it hears that level.
  Shown at the bottom of the menu's effects.

## 3.5 – 2026-12-08

- Delay compensation: "Align" per interface (and per output, with delays per output) chooses
  which are aligned to the slowest; those left out keep their delay.
- Combined interfaces: a clock priority list (Settings → Audio) – the first interface of it that
  is there gives the clock; when it goes the next one takes over, and it gives the clock again
  once it is back.
- Output volume on the interface: an output's fader sets the interface's own level in its
  driver (Core Audio) where the interface has one for that channel – MasterChain then passes the
  signal unscaled; elsewhere it scales it as before. Opt-in: Settings → Audio → Operating
  safety, "Always use MasterChain's own output volume" off (on by default). Levels set before
  are put back to full once MasterChain scales again; only changed levels are set.

## 3.4 – 2026-12-08

- Menu bar: the output volume shows its percentage again (3.3.1 showed dB).
- JSFX: the app no longer freezes now and then when a plugin's context menu is opened in a
  compact window or the menu bar while the plugin is shown in another place too: its other
  views wait while the menu is open (they called the plugin's graphics while it held its lock).
- Mixer: the dB value under each fader (sources, mixes, outputs) shows the level going out now
  (its meter's peak) instead of the fader's position, which is in its tooltip.
- Rules: "All other applications" can get a saved chain too – each application without a rule
  gets it in its mixes (when its chain is still empty).

## 3.3.1 – 2026-12-08

- MasterChain devices ("MasterChain Tab 1" …) are no longer made anew at launch when there are
  none – once made and all removed, they stay away until you make them again (mixer, Settings →
  Audio).
- The menu bar's output volume shows dB like the mixer's faders (the percentage in its tooltip).
- Buffer sizes of 1024 and 2048 frames can be chosen too (Settings → Audio → Real-time).
- JSFX: plugins that read their saved settings only when all are there (`file_avail(0) >= n`,
  as REAPER counts the values left – e.g. "Classic Stereo Loudness Meter") get them back: in
  presets, scenes and after a restart they no longer start with their defaults.
- Menu bar: the outputs' labels in the routing and level view. Swift sources formatted with
  swiftformat (`.swift-version`).

## 3.3 – 2026-12-03

- Adding an interface to the combination no longer adds outputs and inputs to MasterChain:
  put them on its channels in the channel lists, or add all of its channels with the button in
  its row.
- Your names for MasterChain's outputs and inputs stay with them when you put them on another
  interface or another of its channels (or add an interface): the name belongs to MasterChain's
  channel now, not to the interface channel behind it (whose name shows grey until you give
  one). Names given before are taken over – by number, or the interface channel's when you
  change it. Renaming takes effect at once, without setting audio up anew.
- Delay compensation (Settings → Audio): a delay in ms (up to 500) per interface in use, and
  as an advanced option per output on top, so interfaces with different latencies – and what
  comes after them – sound together. "Align to the slowest interface" sets the interfaces'
  delays from the output latencies they report. "Set latest as reference" gives the output that
  sounds latest 0 ms and lowers all others by as much (their differences stay); the reference
  is shown. Applied live after the plugins; each output's
  latency under its fader includes it. The delays go with an interface to another USB port.
- Interfaces are recognized on any USB port: plugged into another one, an interface keeps its
  channel names, its place and channels in a combination, and its role as fallback or stereo
  mix source. A new setting (Settings → Audio → Operating safety) tells two identical
  interfaces apart by their port instead. Identical interfaces get unique names ("Scarlett 2i2
  (2)"), so their channels can be told apart in the combination and the mixer.
- Each channel of an interface is on one of MasterChain's outputs (or inputs) at most: choosing
  one that is already on another channel moves it (the other becomes a placeholder; the menu
  says where it is now), a combination saved with doubles keeps the first, and a scene's output
  hints don't put an output on a channel that is taken.
- Operating safety in view: the mixer's foot, the menu and Settings → Audio show the audio
  thread's load (its longest cycle in the last second, measured in the I/O cycle itself), the
  dropouts since audio was set up (late cycles and Core Audio's overloads; click to count from
  zero; the last one's time in the tooltip) and the buffer. Each output shows its latency under
  its fader (in, two buffers, the chain's plugins, the interface's output side; parts in the
  tooltip).
- When the interface goes: a fallback interface (Settings → Audio → Operating safety) plays
  until it is back, then MasterChain switches back by itself; without one it waits and resumes.
  With a combination of interfaces, the message names the missing interface (its outputs are
  silent, the others play on) and the one that came back. A start that fails while the
  interface is there is tried again (after 2, 5 and 10 seconds).
- MIDI learn on the control, as in a DAW: right-click a fader, mute button or pan control in the
  mixer (mixes, sources, outputs) → MIDI Learn, then move the MIDI control. The control is
  outlined while it learns; the menu shows what is learned onto it and forgets it. MIDI is
  switched on for it if it was off. The list in Settings → Remote control stays for the rest.

## 3.2.1 – 2026-12-03

- (Full) CLAP effects have presets: Presets → Save preset… in the effects window keeps the effect's
  values and state as `presets/clap/<plugin ID>/<name>.clappreset` (CSON, readable like the
  scenes' chains: the values by name, the state in `plugin-states` beside it); applying one loads
  the state into the running effect (new: `mc_clap_load_state`) and then its values.
- JSFX presets of plugins that set their own sliders in their graphics (ReEQ keeps its bands in
  hidden sliders) save and load again: MasterChain reads the plugin's values back before saving
  a preset, before applying one and every 30 seconds (so scenes and the chains keep them too).
  Before, a saved preset held the values from before the changes in the graphics, and applying
  one did nothing because MasterChain took its values for already sent.
- More of the platform-independent logic lives in the Rust foundation, for every system: the
  input mixer's model and what the mixer does to the mixes (`core/src/mixer.rs`, reached from the
  app through `mc_mixer`) and the Audio Unit ↔ CLAP matching and state conversion
  (`core/src/plugin_formats.rs`). The Swift types stay as the app's values; a shared fixture
  (`Tests/Fixtures/Current.mcscene`) checks that both sides read the scene's newer blocks alike.
- Settings → Audio → MasterChain devices: whether the standard devices (MasterChain Tab 1, 2 …) are
  made by default – at launch, and when the setting changes – and how many (1–16, four by
  default). Off: none are made or asked for, devices can still be added by hand. In the file:
  `audio.master_chain_devices.create_by_default` and `.count`.

## 3.2 – 2026-12-02

- `cson_edit` comes from crates.io (0.1); the vendored copy in `ThirdParty/cson_edit` and the
  patch for the private repository are gone.
- The files are written sparingly: settings.cson five seconds after a change, current.mcscene at
  most every 30 seconds while things change (and only when its content changed), both at once
  when the settings window closes, MasterChain quits or goes to the background – so a fader drag doesn't rewrite files on
  the SSD all the time.
- Scenes can hold what MasterChain starts with – the scene loaded at launch and the chains the
  pairs load (`launch`, a part in the save dialog, off by default; applied when parts are chosen
  at load, never by a plain load). The launch choices are one setting now (`launch.scene`,
  `launch.chains` in settings.cson), as are routing, volumes and chains in the working copy:
  MasterChain plays on one device of its own, so nothing is kept per interface any more.
- The readable chains (JSFX sliders and CLAP values as lists with names, an Audio Unit's changed
  parameters, states as files in `plugin-states`, Audio Unit states as XML `.aupreset`) are made
  by the Rust foundation for both systems and the converter (`core/src/readable.rs`); the Mac's
  Swift copy is gone. (A JSFX's sliders weren't listed by name before: Swift encodes `[Int:
  Double]` as an object, which the Swift copy didn't expect.)
- current.mcscene is written only when its snapshot changed; large code files split into
  extension files (`RouterModel_Scenes`, `_Files`, `_WindowStates`, `_Properties`, `_Launch`,
  `_Saving`, `_MixerLayout`, `_MixerMeters`, `_MasterChainDevices`; `StereoRouter_Meters`,
  `_Captures`): the biggest Swift file is under 800 lines.
- Mac: what plays now is a scene, `current.mcscene` (it replaces current.cson): routing,
  volumes, chains, mixer, colors, windows, overview, channel names – written a moment after each
  change, loaded when edited outside MasterChain (at launch too), opened by the Finder like any
  scene. Scenes name no hardware: they note where their outputs played (`outputs`, per pair: the
  interface by name and its channel – the same as Linux scenes), and on other hardware an output
  without an interface goes on the interface of that name; the rest is named for Settings →
  Audio. Scenes hold the mixer whole now: where new applications go, the docked mix and the
  sources' polarity too (scenes of earlier versions leave them as they are). There is no
  ui-state.cson: what MasterChain notes beside what plays (the mixer's layout and tab, the scene
  loaded, markers) is current.mcscene's `state` block; saved scenes with their windows hold the
  mixer's layout too. settings.cson is the only settings file.
- One converter for files of earlier versions, a program of its own: `masterchain-convert`
  (`mac-settings`, `linux-settings`, `chains`, `presets`) – in the app bundle
  (`Contents/MacOS`), built with `make convert` or `cargo install --path convert`. It needs
  neither MasterChain nor its source; the `Tools/convert-*.sh` and `merge-linux-settings.sh`
  scripts are gone. MasterChain names the command when it finds settings of an earlier version.

## 3.1 – 2026-12-01

- Mac: **CLAP effects in the main line** (Full edition; from `feature-clap`, on clack-host):
  the browser, chains, parameters, state and latency, their interfaces in their own windows, the
  effects window, the rack/overview and mixer strips (one place at a time), extra CLAP folders
  (Settings → Effects), A/B and remote control of their parameters, and moving a plugin between
  its Audio Unit and CLAP formats with its state or its parameters by name. In the files their
  values are a list with names and their state a file in `plugin-states`; backups for a Mac
  take the `.clap` bundles along.

## 3.0 – 2026-12-01

**Breaking changes.** MasterChain's files are CSON in new formats: `settings.cson` grouped by
subject (`version: 2`), then settings, current state and UI state in three files (`version: 3`).
Files of 2.x are neither read nor changed; `masterchain-convert mac-settings` converts them and
the scenes (keeping copies of the old files).

- Linux reads the chains the Mac writes readable (JSFX sliders and CLAP values as lists, states
  in `plugin-states`): scenes stay shared between the systems (`core/src/readable.rs`).
- Mac: settings and state in three files – `settings.cson` (how MasterChain behaves),
  `current.cson` (what plays: routing, outputs, chains, mixes – what a scene holds) and
  `ui-state.cson` (windows, tabs, markers); `version: 3`. Chains in `current.cson` and in scenes
  are readable: JSFX sliders as `params` (number, name, value; they count over the plugin's saved
  state), plugins' opaque states as files in `plugin-states` (Audio Units as `.aupreset`).
  **Breaking:** `masterchain-convert mac-settings` converts the files of earlier versions and the
  scenes.
- Mac: Audio Units' changed parameters by name in current.cson and scenes (`params`, beside the
  state file); they count over the state, as a JSFX's sliders do. Windows and the overview are in
  current.cson (they are a scene's part); ui-state.cson keeps tabs, strip widths and markers.
- Mac: backup – Settings → Advanced → *Back up everything…*: settings, state, scenes, chains,
  presets, plugin states and the plugins used (Audio Units for a Mac, JSFX for both) in one
  `.tar.xz`; *Restore a backup…* sets it up on another Mac (plugins installed, JSFX paths
  adjusted).
- Mac: the menu explains the waveform with "!" in the menu bar (a clip lamp lit), with Show and
  Reset.
- Mac: `settings.cson` is grouped by subject with readable names (`version: 2`): `general`,
  `audio`, `mixer`, `effects`, `remote` …, one block per audio interface under `interfaces`
  (routing, `outputs` with `volume_db`, chains, scenes), MasterChain's bookkeeping under `state`,
  what isn't declared yet under `other`. Scenes' settings are grouped the same way. **Breaking:**
  a file of the earlier format is neither read nor changed (MasterChain says so at launch);
  `masterchain-convert mac-settings` converts it and the scenes, keeping copies of the old files.
  Where each setting goes is declared next to its state class.
- One file for the whole state, and scenes that hold it: a scene's new part *All other
  settings* is everything of the settings file no other part holds (rules, audio, remote
  control, plugin folders, language …), so a scene with all parts is MasterChain's whole state;
  loading it offers to restart for the settings read at launch. Linux: settings and current setup
  are one file too (`settings.cson`, a scene with the settings under `allSettings`);
  `masterchain-convert linux-settings` merges the two files of earlier versions. A scene from the
  other system changes only the settings this one knows. The app's language is in the settings
  file now too.
- MasterChain's files are CSON – readable, editable by hand; comments and layout stay when
  MasterChain writes a file again (only what changed changes): on the Mac now
  `settings.cson` in ~/Library/Application Support/MasterChain with all settings and the state
  (chains, mixes, rules, windows …; read at launch, written a moment after each change, read
  again when edited from outside – UserDefaults is only the app's working copy), scenes
  (`.mcscene`, the settings export too) on the Mac and on Linux, the learned MIDI controls
  (`MIDI controls.cson`). Written by the Rust foundation; the Mac's values cross to it as JSON.
  JSON scenes of earlier versions still load. Files for REAPER stay in REAPER's formats.

## 2.1 – 2026-11-28

- Remote control (Settings → Remote control), one command set from the Rust foundation:
  - **OSC** with REAPER's addresses and pattern files (`.ReaperOSC`, read as REAPER reads them):
    layouts made for REAPER (TouchOSC, Open Stage Control …) work as they are. Tracks are
    numbered as in a REAPER project exported from the mixer (each mix, then its sources): volume
    (fader position or dB), pan, mute, solo, name, and per effect bypass (REAPER's "enabled"),
    dry/wet, parameters (EQ bands/Qs/preamp, JSFX sliders, Audio Unit parameters), presets by
    name, next/previous preset, its window; the master is outputs 1/2. MasterChain's own:
    `/masterchain/output/<n>/…` (volume, mute, effects, chain bypass, loading a chain),
    `/masterchain/scene`, `/masterchain/mute` (safety mute). Feedback (names, faders, pans, mutes,
    solos, effects, level meters of tracks, master and outputs – left and right too) goes back ten
    times a second, only what changed – to a host
    and port of your choice or to the device that sends. MasterChain's pattern file can be saved
    as a starting point for your own.
  - **MIDI**: controls learned onto those same addresses (pick what it moves, move the control);
    with an output chosen, motor faders and LEDs follow. Learned controls are a CSON file
    (`MIDI controls.cson`).
- REAPER compatibility as the rule – MasterChain's files are REAPER's:
  - **Chains** are REAPER FX chains (`.RfxChain`): one file that REAPER opens as it is and that
    holds all of the chain – REAPER plays dry/wet (its own `WET`) and the gain staging
    (`MasterChain/Gain`, a JSFX before and after the effect) as MasterChain does; what only
    MasterChain uses (window positions, a JSFX's full path, an Audio Unit's codes, the rack) is in
    `<MASTERCHAIN` blocks REAPER skips; the EQ's name is the plugin's name in REAPER. Saved in
    MasterChain's `FXChains` folder or REAPER's (Settings → Chains & presets → REAPER); both are
    listed, REAPER's own chains too (effects MasterChain doesn't run, like VST, are left out with
    a note).
  - **Your presets** (JSFX, EQ) are REAPER's preset files (`presets/js-<plugin>.ini`): in
    REAPER's presets folder (default when REAPER is installed) or MasterChain's `presets`, both
    read – presets saved in REAPER show up in MasterChain and the other way round. Factory
    presets stay the `.rpl` next to a plugin; the EQ's built-in curves go next to its JSFX.
    Preset libraries (`.rpl`) as in REAPER: *Import/Export preset library…* in the presets menu
    of JSFX and the EQ (the plugins' own data goes along).
  - MasterChain's JSFX (EQ, gain) go into REAPER's Effects folder when a saved chain uses them.
  - **The mixes** export as a track template or project and import back (mixer → ⋯ → REAPER):
    each mix a folder track (volume, pan, mute, solo, its chain, a hardware output per output
    pair), its sources the tracks inside (level, pan, mute, solo, chains; inputs as the tracks'
    monitored inputs); MasterChain's own data (applications, input gains, own chains) rides
    along; templates made in REAPER work too (folders → mixes, tracks with an audio input →
    input sources).
  - Files of earlier versions are translated by scripts, not by the apps:
    `masterchain-convert chains` (`.msfxchain` → `.RfxChain` in `FXChains`) and
    `masterchain-convert presets` (your presets' `.rpl` → REAPER preset files). Launch and rule
    settings that named an `.msfxchain` need choosing again.
  - All of it read and written by the Rust foundation, the same on Linux.

## 2.0 – 2026-11-27

**Breaking changes.** The migration code of earlier versions is gone: settings, scenes and chains
of versions before 1.12 (and their stereo mix) are no longer converted – update through 1.12
first, or start anew. The editions (Minimal, Basic, Graphics, Full) are a build option now
(`make EDITION=…`), not branches.

- Mixer window: the tabs' contents are centered (strips, matrices, graph narrower than the
  window); on opening or switching tabs the window grows to show the whole tab and to the tab's
  smallest size (it doesn't get smaller on its own – that let the content stick out); the
  matrix is as wide as its matrices.
- Effects window, the same for every plugin: “Interface | Controls | Both” for each (the EQ: its
  curve or its bands; JSFX: graphics or sliders; Audio Units: interface or parameters; both: the
  interface above, the controls below – they fold away with their heading, the interface then
  takes their room); one choice for all. Reload is
  the round arrow as in the plugin windows (also for a JSFX plugin that failed to load), and a
  folder button shows the plugin's file in Finder (an Audio Unit's bundle; the EQ: its presets
  folder) – in the effects window and in every plugin window. JSFX: “Choose file…” is gone
  (Replace… opens the plugin browser).
- No more “main mix”: what plays in no mix of its own (“Everything else”, explained in its
  tooltips) plays in the mixes it is routed to; new applications arrive in the mixes chosen for
  them. Any mix can be docked on the mixer's left with the pin on it. Where audio is redirected
  from is chosen in the menu bar (and Settings), no longer in the mixer. The menu's routing
  presets act on the mixes that play everything else.
- Tidied: code and translations nothing used any more were removed.
- Effects window: the gain staging switch is no longer in the title bar (it stays next to the
  chain's menu and in Settings).
- “Everything else” and “new applications” apart, both for several mixes: what plays in no mix
  of its own can be routed into several mixes (input matrix, its row now first; “Everything
  else plays here” in a mix's menu); where applications that start playing without a rule
  arrive is a choice of several mixes of its own (Settings → Mixer, the rules window, “New
  applications come here” in a mix's menu, and a row of its own at the top of the input matrix,
  set apart from the sources with “Everything else”) – one strip in each, the same chain.
- Effects window: whose chain it shows is now clear at a glance – a heading with its icon, what
  it belongs to (output pair, mix, mixer source and the mixes it is in) and its name; the output
  pairs stay one click away, the mixes and sources are in one menu (“Everything else” apart,
  at its end).
- Menu bar outputs, much lower: the mixes' names once above all pairs (larger, up to two lines,
  their columns as wide as the menu allows, the full name in the tooltip); each pair one line – its label, a cell per mix (⇄: swapped),
  its volume beside (below with more than four mixes); with unlinked stereo pairs a line per
  channel with small cells (22 pt, as before). What a pair plays and its channels' names are in the card's tooltip.
- Fixed: the menu bar hung for seconds when audio was set up anew while Core Audio's I/O thread
  was stuck (e.g. while macOS asked for permission to record audio): stopping audio waited for
  it on the main thread. Stopping now happens on the setup queue too – the audio thread writes
  silence and leaves the engine alone at once, the I/O, aggregate device and taps go behind it.
- Fixed: the menu still couldn't be opened while audio started (e.g. right after allowing audio
  recording): the device list, which the setup itself changes (its aggregate device), was read
  on the main thread meanwhile – waiting for Core Audio – and could even start the setup anew.
  Now it is read once audio runs; the menu takes the system output's name as last read.
- Launch: the first contact with Core Audio (loading its drivers, listing the devices – after
  login sometimes seconds) happens off the main thread; the menu opens at once and says that
  MasterChain waits for Core Audio, then everything loads. How long Core Audio took and how long
  the rest of the launch took on the main thread are logged (Console) when it is long.
- Mixer: narrow strips stay tidy – the FX bar drops the latency first, then puts its buttons
  into one menu (…); the input gain drops its label, then its value (in the knob's tooltip);
  texts never break into single letters, and plugin views stay inside their strip (cut at the
  right, the plugin's window shows all of it).
- Mixer: every strip's FX bar has a button for the effects window next to the rack button (the
  chain with all its effects); ＋ now adds an effect right away (the plugin browser).
- Audio is set up off the main thread: making the taps and the aggregate device and starting
  its I/O (Core Audio can take seconds for it, at login or with an interface waking up) no
  longer stops the menu bar or the windows. Meanwhile the menu shows “Starting…” (an hourglass
  in the menu bar); a stop or another start meanwhile takes over cleanly, and mixes or rules
  changed meanwhile follow once it runs.
- Graph: dragging two connected nodes onto each other once more takes the connection away – a
  source onto a mix it is in (or the mix onto the source), a mix onto outputs it plays on (or
  the outputs onto the mix). Dragged the other way round, they connect as well.
- Menu bar: notices keep the menu's width – a message shows at most three lines (“More” for the
  rest, all of it in the tooltip, selectable), the safety mute a short line with its button
  below, the aggregate-device warning at most four lines.
- Tests: presets (REAPER libraries), chains and scenes through real files – saved, read back,
  saved over, read again; scenes with every part (mixer, input gains, channel names, overview,
  display, capture), with chosen parts, and from earlier versions; broken and missing files.
- Mixer and graph: output pairs go by their channels' names where they have any (your own from
  Settings → Audio, or the interface's) – “Monitor L/R” instead of “Outputs 1/2” (the numbers
  in the tooltip and the mixes' output menus).
- Mixer: an empty mix shows one narrow panel – “Add source” with an (i) that tells how sources
  get there – instead of the hint and the add strip side by side.
- Mixer window: each button that opens it (menu bar, overview, settings) opens its own tab –
  Mixer the mixer, Matrix the matrix, Graph the graph, Rules the rules; on opening or switching,
  the window grows (as far as the screen allows) to show all strips or the whole matrix. A tab
  that needs less room starts at the top (the rules no longer float in the middle).
- Input matrix: the rows keep their order (applications by name, then the inputs with each
  stereo pair after its channels, the MasterChain devices by name) – a row no longer jumps when
  it goes into a mix or out of one – and each source is there once.
- Inputs that would feed MasterChain back into itself are marked right where they are routed
  (input matrix: a mark at the row, its cells locked; the mixer's add menu: “would feed back”),
  instead of a message in the menu bar.
- Fixed: the menu bar could hang (beach ball) while the audio started: the wait for Core Audio
  after a stop (up to half a second) no longer blocks the main thread, and at launch the audio
  starts once the menu bar is up. A start that takes longer than 200 ms is logged (Console,
  category audio) with its duration.
- Fixed: release builds failed with SwiftPM's newer build system ("unable to open dependencies
  file … -primary.d"): a release is a whole-module build again by default (`SWIFT_WMO=1`);
  `SWIFT_WMO=0` only with `SWIFT_BUILD_SYSTEM=native`.
- Safety mute (as in REAPER; Settings → Audio, on by default at +6 dBFS): an output pair whose
  level goes over the limit goes silent at once in the shared engine, in that very block, and
  stays so until let play again – a notice on screen, a banner in the menu and the mixer, a mark
  at the strip and the menu bar icon.
- No feedback loops: the inputs of a loopback device (BlackHole, a MasterChain device …) that
  MasterChain also plays on can't be a mix source; ones already in a mix stay silent, with a
  message.
- Mixer: clip lamps over the meters of mixes and outputs – the highest peak since the last click,
  red once it reached 0 dBFS until clicked; the menu bar icon marks a clip and a message to read.
- Messages have × to close them (problems of the audio go by themselves once it runs again).
- A chain's latency (its effects' lookahead …) in its mixer strip and the effects window, orange
  from 20 ms.
- Mono check per output pair ((L + R) / 2 after its chain; the routing stays) and polarity (Ø) per
  source, in the shared engine.
- Empty mixes, chains and overviews say how to fill them.
- A/B per effect (EQ, JSFX, Audio Unit), beside its presets.
- A strip's gain stages and their sum in its level's tooltip; German terms evened out
  (Ausgangspaar, Kanalzug, Ein-/Ausgangspegel).
- Logging through `os.Logger` (subsystem `de.masterchain.app`, categories audio, plugins, model)
  instead of `NSLog`: filterable in Console.
- All keys of the settings in one place (`Model/Keys.swift`, 78 of them) instead of a part in
  `RouterModel.Keys` and the rest as strings where they were used.
- The plugin windows' contents share one base (`GainStagingFrameView`: the gain staging strips
  left and right, their separators, the space between them); the Audio Unit's and the JSFX
  plugin's lay out only their middle. The Audio Unit window shows the separators too now.
- `onMainSoon { … }` (`Windows/MainThread.swift`) instead of `DispatchQueue.main.async {
  MainActor.assumeIsolated { … } }` in 23 places.
- `EffectsEditor.swift` (1,150 lines, five subjects) split: `Effects/` (window, editor, EQ views,
  drag and drop) and `Windows/Controls.swift` (knob, sliders, resize bar, scroll wheel).
- The app's sources in folders by subject: `Model/`, `Audio/`, `Plugins/`, `Windows/`, `System/`
  (beside `Mixer/`, `Overview/`, `Settings/`, `MenuBar/`).
- The EQ's curve and the volume sliders' gain come from the Rust foundation (`mc_eq_curve`,
  `mc_volume_gain`): the filters drawn are the ones that run; the Swift copy of the filter math
  (biquads, sections, response) is gone. The Swift tests call a function the cleanup had removed
  no more (`mc_engine_set_follows`).
- What the mixer does to the mixes as values in `MasterChainCore` (`MixOperations.swift`: move a
  source, order, a mix on a pair, sources without doubles, linked faders, routes when a mix
  goes), with tests; the model applies the result. One `Debouncer` for the delayed saves, the
  restart and the undo steps (instead of five hand-made ones).
- The effects' own windows (JSFX graphics, EQ, Audio Unit) share one base
  (`PluginWindowController`: window, title bar, frame to remember and put back, gain staging,
  closing); each keeps only its content and what only it does.
- The overview's effect graphics come from `EffectGraphics` too (it knows an Audio Unit's
  interface, controls or both now) instead of a copy of it; an Audio Unit's saved state is set
  and left out through `EffectKind.audioUnitState` / `EffectSlot.withoutOwnState`.
- The settings window's code in `Sources/MasterChain/Settings/` (window and search, general,
  audio, the other categories), the menu bar's in `MenuBar/` (content, outputs, effects);
  `MasterChainApp.swift` holds only the app and its delegate.
- File names with `_` instead of `+` (`RouterModel_Mixer.swift`, `StereoRouter_Setup.swift` …).
- Model, step 2: the 68 properties whose change only saves a setting (or nothing) live only in
  their state class (`audioState`, `effectState`, `mixerState`, `viewState`), which saves them
  itself; views and the model use them there (`model.viewState.glassWindows`). `RouterModel`
  keeps the 28 whose change sets something up (routing, volumes, chains, mixes …).
- The model's observed state in four classes by subject (`RouterState.swift`: `AudioState`,
  `EffectState`, `MixerState`, `ViewState`); `RouterModel` hands each property on and keeps
  what happens when one changes. Every file that uses the model no longer expands the
  observation macros of all 96 properties (about 0.2 s each to compile); views stay as they
  were (`model.inputMixes` …).
- Fixed: a mix showed twice in the color settings.
- Builds: the expressions the compiler took longest on (a strip's background: 4.9 s; others
  0.2–0.7 s) written as plain statements.
- Tooltips after 0.3 s instead of the system's 1.5 s; the (i)s show their text at once (on
  hover, or a click).
- Menu: each output pair's volume (mute, level, volume keys) beside its routing in its card,
  instead of a list of its own below; "Launch at login" in one row with the buttons.
- Builds: a release compiles the Swift files in parallel and incrementally by default
  (`SWIFT_WMO=0`; `SWIFT_WMO=1` for the whole-module build as before).
- The menu shows at most 3 output pairs (routing, volumes, effects); "Show all outputs" shows the
  rest.
- Meters: a peak hold on every level meter (the highest peak held 1.5 s, then falling; red when
  it reached 0 dB). Mixes and outputs show their RMS level (300 ms) as the solid bar, the peak
  lighter above it, and beside them a loudness bar (LUFS on the same scale: momentary as the
  bar, short-term as the line). RMS in the shared engine.
- Quicker builds: `make DEBUG=1` builds Swift as a debug build (incremental: a change compiles
  only what it affects) and keeps the Rust engine optimized (`RUST_DEBUG=1`: that unoptimized
  too); `make timing` lists the Swift code that takes longest to compile.
- Colors (color coding on): a mix's sources in the mixer are framed lightly in their mix's color –
  one color per mix or pair in the mixer, the matrix, the graph and the menu.
- Fewer windows: the routing matrix, the audio graph and the rules for applications are views of
  the mixer window (Mixer · Matrix · Graph · Rules at its top); the menu's buttons open it at
  that view.
- Settings tidied: no second "Windows" section (the window buttons under Advanced went – the
  menu opens them), the chain's single view only once (Chains & presets), "Make all MasterChain
  devices anew" under Advanced.
- Loudness meters (EBU R 128, K-weighted, in the shared engine): mixes and outputs show their
  short-term loudness (3 s) in LUFS below their faders, the momentary one (400 ms) in its
  tooltip (Settings → Mixer turns it off).
- Fixed: deleting a rule in the rules window crashed MasterChain.
- Faders: ⌥ or ⇧ while dragging moves them ten times finer (from where they are); a detent at
  0 dB (not while fine).
- VoiceOver: faders, pan and balance, knobs (gains, dry/wet, EQ Q) and sliders (EQ bands, JSFX
  and Audio Unit parameters, the menu's volumes) say whose they are and their value
  ("Main mix, -6.0 dB"), and can be set with the arrow keys.
- Undo and redo (⌘Z, ⇧⌘Z, also in the menu): routing, volumes, chains and their effects'
  settings, EQs, mixes and their sources. A fader drag is one step; what MasterChain changes on
  its own is none. A notice shows what was undone.
- REAPER preset libraries (`.rpl`: EQ and JSFX presets) are read and written by the Rust
  foundation only (`masterchain_core::rpl`, as on Linux) – `RPL.swift` keeps the values (about 70
  lines of the parser and writer gone). `MasterChainCore` now links the Rust foundation.
- The audio router's setup (taps, aggregate device) and format handling (buffer size, sample
  rate, format changes) in extensions of their own (`StereoRouter_Setup`, `_Format`); the
  real-time path stays in `StereoRouter.swift`.
- The overview window's code split into `Sources/MasterChain/Overview/` (model, window, view,
  column view); middle-button scrolling has a file of its own.
- The mixer window's code split by subject into `Sources/MasterChain/Mixer/` (window, strip
  parts, mixes, sources, controls, outputs) instead of one file of 1,900 lines.
- An effect's small graphics (menu, mixer strips) come from one view (`EffectGraphics`) that knows
  how each format shows itself, instead of a switch over the formats in each place.
- `RouterModel` split by subject: `RouterModel.swift` keeps the state (about 1,200 lines instead
  of 4,500), the rest in `RouterModel_Mixer`, `_Effects`, `_Plugins`, `_Presets`, `_Files`,
  `_Windows`, `_Outputs`.
- One window frame for MasterChain's own windows (`AppWindow`: settings, mixer, routing matrix,
  graph, rules) instead of a copy in each.
- Settings read where they are declared (`Stored.bool/string`), not one by one in the model's
  init.
- One branch for all editions: `make EDITION=full|graphics|basic` (full by default) chooses what
  is built – `Package.swift` reads it (`MASTERCHAIN_EDITION`), each edition builds in a place of
  its own (`.build/<edition>`). The edition branches differed only in those lines of
  `Package.swift`.
- (Branch `no-migrations`) Unused code removed: listening to applications in no mix for meters
  (they have no strip any more), the overview's own middle-button scrolling (all windows have it
  now), the stereo mix's remains in the audio router, the unused per-effect rack zoom (macOS and
  Linux chain files) and its fixed zoom of plugin views, "compact racks", helpers only the tests
  used, two functions of the C interface and the engine's stereo mix meters, the old Rust mixer
  module, the old JSFX file check (the scanner replaced it), about 200 German translations of texts
  that are gone.
- (Branch `no-migrations`) Everything that was only there for older versions is gone, as if this
  version were the first: taking over MultiStereo's settings; the single EQ per pair; shared EQ
  settings; scenes as `.mcstate` and their aux outputs (`follows`); outputs playing inputs
  directly; taking the chosen interface's settings over to MasterChain's own outputs (a first
  launch sets them up from an interface with several outputs, else the default output); the
  stereo mix (its data, its routing straight onto output channels, its volume, its migration into
  the main mix); mixes saved as a bare list; on Linux the JSON settings and the former folder
  names. The menu bar's routing presets set where the main mix plays; without saved routing the
  outputs play only the mixes on them (the first mix: on all of them). Settings, chains and
  scenes of earlier versions are not read on this branch.

## 1.12 – 2026-11-26

- The stereo mix is gone: the main mix takes its place – an ordinary mix (with the screen icon)
  that applications without a rule arrive in, each with a strip of its own, and that plays
  everything else directly (what plays in no mix of its own, e.g. system sounds – no strip). What the stereo mix had – its sources, chain, routing onto the outputs, volume,
  pan, mute, name – goes to the main mix once. There is always one mix at least; the main mix is
  chosen in Settings → Mixer, the rules window or a mix's menu. Engine: the main tap as a mix
  source.
- Mixer and audio graph: ⌘ held while dropping a source on a mix gives it a strip there as well
  (it stays where it was); in the graph "Also in mix" in a source's menu, and applications in no
  mix are there to drag into one.
- The middle mouse button held and moved scrolls in every window (single views, mixer, effects,
  matrix, graph …), not only in the overview.
- Volume overlay: the level as a percentage too.
- Mixer: a source also in the main mix and other mixes at once ("Also in mix" lists every mix;
  added to the main mix it stays there while other mixes have it); the main mix has "Add source"
  too. Explanations speak of the main mix (the mix applications without a rule arrive in) instead
  of the stereo mix; the rules window shows the rule for all other applications (which mix they go
  to) at its top; the routing matrix marks the main mix with a tray.
- Fix: the routing matrix could crash when a mix was removed or the mixes reordered while it was
  open.
- Mixer: the stereo mix is a mix like the others – among them in their order (dragged, "Move
  left/right"), with a name of its own ("Mix 1" until it has one; mixes without a name are
  numbered by their place). It still takes what plays in no other mix.
- New applications (that start playing, without a rule of their own) go to a mix of your choice
  (Settings → Mixer, or "New applications come here" in a mix's menu); that mix shows "New apps"
  with the choice of what they come from (system output, all interfaces, a device) below its
  name. In another mix than the stereo mix, each such application gets a strip of its own there.
  That mix is docked on the mixer's left (the others scroll beside it, nothing overlaps); the pin
  next to "New apps" (or Settings → Mixer) puts it among the other mixes instead.
- Mixer: a source (application, input, device) in several mixes, each with a strip of its own
  (level, pan, mute; the same effect chain, it runs once) – "Also in mix" in its strip's menu (or
  "Add source" in the other mix). Its faders can be linked with the chain button below its mute
  and solo: linked faders move together.
- The interface follows the model with Swift's Observation (`@Observable`) instead of
  `ObservableObject`: a view is drawn anew only when what it shows changes, not at every change
  anywhere (dragging a fader in the mixer no longer redraws the effects window, the overview and
  the settings). AppKit windows follow what they show the same way (`ModelObservation`).
- JSFX plugins are found by the Rust foundation (`masterchain_core::jsfx`), the same on macOS and
  Linux: folders searched recursively, each plugin with its name, tags, visible sliders, graphics,
  MIDI only, instrument – as the Mac did before (its Swift scanner went). On Linux the plugin list
  now finds plugins the way the Mac does (any file name, includes and other files left out).
- Mixer: mixes put in another order – dragged by the icon at their strip's top onto another mix
  (onto the stereo mix: to the end), or "Move left/right" in their menu. Their chains, colors and
  routing go with them.
- Mixer: the outputs as strips ("…" → "Show the outputs as strips"): each output pair with its
  effect chain, mute, volume (the same as the volume keys and the menu set), its meters (after the
  volume) and whether the volume keys change it. Set apart from the mixes by a double line and a frame of their
  own with an "Outputs" label. Below its name, a menu of what it plays (the stereo mix, the input
  mixes), each switched on or off there.
- Mixer: the mixes', the stereo mix's and the outputs' faders have a mixing desk's cap – long,
  light, shaped for the fingertip, with a red line across (the strip's color with color coding);
  with glass windows a white-tinted glass cap.
- Smaller code base: the rack windows' zoom and fit logic (no longer used since the single views),
  unused functions and settings fields removed; the source icons (mixer, audio graph) and the
  placement switch (plugin and single view windows) are one view each.
- Faster build: ysfx (C++, the largest part of the Rust build) compiles in parallel – on four cores
  about 14 s instead of 39 s; the result is the same.
- Audio first: a change of values only (gain staging, dry/wet, EQ bands, JSFX sliders – e.g. a
  slider being dragged) goes to the running effects directly; before, every step set up all chains
  anew for the engine and redrew much of the interface. New chains only when the effects
  themselves change. EQ settings saved once after a run of changes; the JSFX data copied every
  30 s no longer sets up the chains anew. Meters refresh 20 times a second (was 30), plugin graphics
  at most 30 frames a second – both set in Settings → Windows.
- Real-time mode (Settings → Audio): a small audio buffer (32–512 frames) for low latency, with
  fewer screen updates; shows the buffer as it runs and the plugins that add latency of their own
  (and the longest chain's together).
- Unused rack code removed (the single views took its place); the "Compact racks" setting went
  with it. In an overview column with a whole chain, the chain's name is shown once (not again on
  every effect, nor when the column's title already says it).

## 1.11 – 2026-11-26

- Single views replace the rack windows: a chain (output, source, mix, stereo mix) opens in a window
  of its own as a column or a row (switch in the title bar), with everything an overview column has
  (plugin sizes, interface/controls, gain staging); kept per chain.
- Overview: a column or row with a whole chain is the rack itself – its effects directly in it (no
  rack frame inside the column any more), the column marked in the chain's color (tint and frame);
  single effects keep the color of their own chain. "Open in a window of its own" in its menu opens
  the chain as a single view. Tall plugins (higher than wide) that follow each other stand side by
  side there too, left to right in the chain's order (the order never changes).
- Menu bar: the stereo mix capture is labelled "Redirect from".
- Overview: columns and rows put in another order – dragged by their icon onto another one, or
  "Move left/right" ("up/down" for rows) in their menu; rows that follow each other stand one below
  the other; built-in views "All Outputs as Rows" and "All Mixes as Rows" (each chain across the
  whole width, its effects side by side).
- MasterChain plays on outputs of its own: the channel list in Settings → Audio (each channel on an
  interface's channel or a placeholder), with the interfaces behind it – no output interface to
  choose any more. Routing, volumes, chains, scenes and names belong to these outputs. Set up once
  from the interface chosen before (its channels become the outputs, what was kept for it is kept
  for them). The menu shows the outputs and their interfaces ("Interfaces…" opens the settings).
- JSFX: the plugin's own saved data (`@serialize` – where plugins like ReEQ keep their settings) is
  saved with presets and loaded from them, and kept with the effect (chains, scenes, between
  launches); before, ReEQ's presets saved and loaded nothing.
- Effects' context menus (effects window, mixer, rack, overview): "Move to" and "Duplicate to" any
  chain – outputs, sources, mixes, stereo mix.
- Combined interfaces: interfaces and channels (added, removed, put elsewhere, the clock) are edited
  without setting audio up anew at every step – "Apply" (or closing the settings) takes all of it at
  once; "Revert" drops the changes.
- Your own channel names come first everywhere and are saved with scenes (a part of their own,
  checked or not when saving and loading) and with settings exports; loading puts them back (also
  onto the device, if set so).
- Combined device: a channel on an interface's channel has that channel's name – one name, set in
  either place (only placeholders have names of their own).
- Settings → Audio → Channel names: clearer – inputs and outputs side by side, each channel an
  editable field (the driver's name grey in it), an explanation; not shown for the combined
  device (its channels are named in its own lists).
- Settings → Audio: inputs left, outputs right (combined device), inputs first (channel names);
  channel names are kept as they are typed, with Return and when the field is left (they could
  get lost before).
- Sample rate changes set audio up anew by default (safer than following live; Settings → Audio:
  "Sample rate changes set audio up anew"). Changed in Settings: audio stops, the rate is set, and
  it starts again once the interface runs at it.
- Settings → Audio: the sample rate of the interface that gives the clock (the output interface,
  the combination's clock interface, an aggregate's main device); MasterChain follows it live.
- Volume keys: outputs nothing is routed to (no channel, no mix) keep their volume; Settings →
  General: "Volume keys also change outputs nothing plays to" (off by default).
- Channel names, the other way round (Settings → Audio → Channel names, "Write the names to the
  device too"): your names are set on the device itself where its driver gives only standard names
  ("Output 3") and allows it – for the combination, on the interfaces' channels they play on.
- Channel names of the combined device: your own, else the names set on its aggregate device
  (Audio MIDI Setup), else the interfaces' driver names.
- Audio Units: asking where the mouse is costs nothing again while no plugin is scaled as a picture
  (plugins ask very often – JUCE ones reacted a little late).
- Audio Units, interface scaling "Automatic": the standard way for every plugin (JUCE ones too – no
  longer as a picture); one running in a process of its own at its own size.

## 1.10 – 2026-11-26

- Overview: an Audio Unit shows its interface, its controls or both (one below the other), chosen
  per effect in its header; Controls frees the interface for other places.
- Plugins in a process of their own are marked: an orange ⓘ on their interface (tooltip: why they
  aren't scaled) and a note in their scaling menu (its icon changes too).
- Audio Units running in a process of their own (macOS does that for some, e.g. Intel plugins under
  Rosetta; Luftikus here): "Automatic" shows them at their own size – they check where the mouse is
  themselves, so scaled (or as a picture) their buttons missed; they are told anew where their
  interface is after it moved between places, and when its window moves or is activated (its
  buttons then took a click only after the window was activated anew).
- Quitting MasterChain: what plays to the MasterChain devices (browser tabs …) goes on to the device
  the stereo mix took it from, not to the device they wait on while MasterChain runs; at the next
  start they are set back (moved, not made anew – applications keep them).
- Effects window: an Audio Unit's interface scaling (and "Copy diagnostics") next to its presets.
- Audio Units: "Copy diagnostics" in a plugin window's scaling menu (events handed on, the views and
  their layers – for interfaces that don't take clicks); a scaled plugin's own place starts at the
  top left of where it is shown.
- Combined interfaces: MasterChain's channels (counts, placeholders) are its own, apart from the
  aggregate device; that one is optional ("Also as a device for other applications").
- Combined interfaces: the combined device's outputs and inputs are its own – added and removed in
  Settings, each put on an interface's channel or left a placeholder; they keep their numbers
  whatever the interfaces have (set up once from the interfaces in order, or anew on request);
  outputs and inputs side by side, each with a name of your own.
- Combined interfaces: its channels don't depend on the interfaces any more – it stays in the list
  and MasterChain keeps playing on it when none of them is there (on placeholders, with the system
  output's clock); an interface coming or going sets audio up anew with the channels where they
  are. MasterChain builds its audio from the combination itself, not from the aggregate device
  (that one is for other applications).
- Audio Units "As a picture": a release always reaches the plugin (buttons such as Luftikus's
  frequency switches took one click and then none until the window was focused anew); a place the
  interface has moved away from no longer catches the mouse (the overview's rows); entering is
  handed on too.
- Combined interfaces: the layout stays as set up – an interface's number of channels is kept even
  when it has fewer now (also gaps: those channels play into placeholders until it has them) or
  more (left out); "take its channels now" (in Settings) changes it on purpose.
- Settings → Audio → Channel names: names of your own for the interface's outputs and inputs (per
  interface, also for the combined one); they replace the driver's names in the routing, the mixer
  and the menus.
- Audio Units "As a picture": operable – where the mouse is (as plugins read it themselves, e.g.
  JUCE's for hovering, buttons and knobs) is handed on in the plugin's own coordinates too, like
  its events.
- Mixer, effects lists hidden (low mixer): no fader height handle, the faders reach up to the FX
  bar.
- Overview columns: gain staging strips over the effect's whole height, as in rows.
- Combined interfaces (Settings → Audio): several interfaces as one device, "MasterChain Combined"
  (a real aggregate device, also for other applications), in an order of your choice – its outputs
  and inputs are numbered in that order; the clock interface is chosen there. An interface that
  isn't there keeps its channels as silent placeholders, so the others keep their numbers (routing,
  chains, scenes); the device is made anew when interfaces come or go. Playing on another interface
  too: add it to the combination.
- Audio Units: JUCE plugins are recognized by all of JUCE's view class names (Luftikus was not:
  drawn unscaled while the mouse went to the scaled places, so buttons and knobs missed); plugin
  windows put their title bar buttons and badge into the bar again once shown (they could be
  missing outside the minimal title bar).
- Scenes: the overview's view (columns, rows, mixer half) as a part of its own – checked or not
  when saving and loading, like the other parts.
- Overview rows: each effect as high as the row (its gain staging strips too, the plugin as large as
  fits between them); its width dragged at its right edge (its
  content scales with it, as far as the row's height allows; double-click: a share of the row
  again); wider than the row together, the row scrolls sideways.
- "Quit" in the Dock (and ⌘Q in a window) asks whether MasterChain keeps running in the menu bar
  (its windows close) – or does one of the two without asking (Settings → General). The Quit
  button in the menu, the command line and logging out quit as before.
- Audio graph: follows the mixer's "Show idle MasterChain devices" – off, devices nothing plays to
  are left out (as in the mixer); on, every MasterChain device is there, also one in no mix (drag
  it onto a mix to add it).
- Mixer: "Outputs" stands left of its menu (one line); in a low mixer (the overview's) the strips'
  effects lists are hidden – the FX bar with the chain's power button stays – and the faders get
  shorter instead of the strips running out at the bottom.
- Audio Units: interface scaling per plugin (rack zoom menu; a button in its window's title bar) –
  Automatic, Standard, As a picture, Own size. "As a picture" scales what the plugin draws and
  hands the mouse on in its own coordinates, for plugins that keep drawing at their own size when
  scaled (JUCE plugins such as Luftikus: chosen automatically for them).

## 1.9 – 2026-11-26

- Overview: a rack in a column narrower than 300 pt gets narrower too, its plugins smaller with
  it (it kept the rack window's smallest width and was cut at the column's edge).
- Overview overlay: plugins' own pop-up menus and dialogs no longer hang MasterChain – the overlay
  (and the dimmed screen) are at the normal window level now, so these windows come above it
  instead of opening behind it and holding on to the mouse.
- Overview: the mixer is at least a fifth of the window high (and never lower than its strips
  need); low mixers get short faders instead of strips cut at the bottom.
- Overview: a plugin in a rack column no longer reaches into the next column – the rack is as wide
  as its column, a plugin at a fixed zoom is at most as wide as the column leaves it – with the gain
  staging strips beside it, less (smaller there, in proportion) – and columns and rows clip what
  they show. Rack windows count the strips in the width a plugin at a fixed zoom needs.
- Gain staging strips in the rack: the ring meter no longer overlaps the Out knob and dry/wet (it
  has room of its own; in tight space it gets smaller).
- Overview: the mixer half fits its height (it slid out at the bottom: it kept the mixer window's
  smallest size).
- Mixer bar: no more overlapping when the window is narrow – New mix and the MasterChain devices
  stay, the explanation is a tooltip (ⓘ), and idle devices, the graph, the rules and the audio
  processes went into a "⋯" menu.
- Overview: a "Windows" menu – effects window, rack, input mixer, routing matrix, audio graph,
  rules for applications, settings (from the overlay, the overlay goes first).
- Plugin windows: a reload button in the title bar ("Reload plugin" also in the rack's zoom menu,
  the compact rack's context menu and the mixer's effect menu) loads the plugin anew with its settings – for interfaces drawn wrongly after moving between
  places or scaling (Audio Units, JSFX).
- Overview overlay: the mixer's height and the columns' widths can be dragged again and again
  (the overlay was moved by its background, which took those drags); it moves by the grip at the
  top left or ⌘-drag.
- Overview overlay looks like one: no title bar (only the content on glass, rounded, with a
  shadow; moved by its background), the screen dimmed behind it (a click there hides it), fading
  in and out. As a normal window again, it gets its title bar back.
- Overview: resizing no longer freezes MasterChain – dragging a column's or row's edge or the
  mixer's bar shows a line with the new size, applied when the mouse is let go; while the window
  is resized, its content keeps its size and is laid out anew at the end.
- Opening MasterChain while it runs (Finder, Spotlight, Launchpad, the Dock) shows the overview.
- Overview overlay: ⇧⌘M (in any application) shows the overview above every window and in every
  space, also over full-screen apps, on the screen with the mouse – like Spotlight. The shortcut
  or Esc hides it again (so does switching to another application), and the application you were
  in comes back to the front. Settings → General: on or off, and another shortcut (click it, press
  the keys); also `masterchain://overview`.
- Rack: "Interface" in the zoom menu shows only the interface; "Interface and controls" puts the
  folding "Controls" below it – also with the gain staging strips (they came beside it there).
- Overview: dragging with the middle mouse button scrolls the column, row or rack under the mouse
  (the content follows the mouse; across the columns sideways too).
- Overview: the view "All Mixes + Stereo Mix" (the stereo mix's rack, then every mix's, as
  columns); the stereo mix's chain also as a column's rack and as a single channel strip.

## 1.8.2 – 2026-11-26 (`feature-clap`)

1.8 plus CLAP effects (Full edition): the CLAP host in the shared engine, now on clack-host.

- CLAP (branch `feature-clap`): the host runs on clack-host instead of clap-sys – the same
  effects, windows (embedded on the Mac, X11 on Linux), timers and file descriptors, with far less
  `unsafe` code; host log and thread check for the plugins.
- CLAP interfaces in the effects window, the rack and the mixer (branch `feature-clap`) fill the
  width there is: resizable plugins get that size, the others are scaled (keeping their
  proportions). Still one place at a time: CLAP gives a plugin one interface (JSFX graphics,
  drawn by MasterChain, stay in several places at once).
- CLAP windows like the other plugin windows (branch `feature-clap`): the pair's badge in the title
  bar, the plugin below a minimal title bar, a smallest size for resizable plugins.
- CLAP windows (branch `feature-clap`): the In/Out gain staging strips left and right, shown and
  hidden with the button in the title bar, remembered per effect – as in the other plugin windows.

- CLAP interfaces everywhere (branch `feature-clap`): in the effects window (Interface | Controls,
  as for Audio Units), in the rack and in the mixer strips, too – one place at a time (a plugin
  has one interface); the others offer "Show it here". Windows of resizable CLAP plugins reopen at
  their size (at launch, with chains and scenes).
- CLAP plugin windows on the Mac (branch `feature-clap`): a CLAP effect's own interface in its
  window (CLAP's Cocoa window API, embedded) – opened like other plugin windows (a click on the
  effect, "Open in window"), at the size the plugin wants, resizable when the plugin allows it,
  following the plugin when it resizes itself; placement and the pair's tint as in the other
  plugin windows.
- Test branch `feature-clap-clack` (from `feature-clap`): the CLAP host on `clack-host` 0.2
  (crate `clap-clack`, the same API as `clap` on `clap-sys`) – the C interface and the Linux app
  use it there. The same effects load and run (tested with the DPF plugins on Linux: all 15),
  parameters, state and latency; not in this variant: plugin windows (Linux) and the timer and
  file descriptor extensions.
- CLAP (branch `feature-clap`): more folders to look in (Settings → Effects); the browser says where
  it looked when it found none; one reload button for all formats.
- Audio Unit ↔ CLAP (Full, branch `feature-clap`): an effect whose plugin is installed in the
  other format too can use that one ("Use the CLAP version" / "Use the Audio Unit version" in its
  context menu, offered in the effects window when the plugin couldn't be loaded here). The same
  plugin is recognized by name and vendor; its whole state carries over for plugins made with
  JUCE (the same bytes in both formats), else its parameters by name (as a share of each range,
  when it was loaded). A note says what was taken over.
- CLAP effects (Full, branch `feature-clap`): the CLAP host of the Linux version now runs on the
  Mac too (in the shared engine). Found in ~/Library/Audio/Plug-Ins/CLAP,
  /Library/Audio/Plug-Ins/CLAP and `$CLAP_PATH`; in the plugin browser (by vendor), with their
  parameters as sliders and menus in the effects window and the rack, their whole state saved
  with chains and scenes (the same format as on Linux, so chains move between the two), their
  latency followed (dry/wet lines up). Their own windows aren't supported on the Mac yet.

## 1.8 – 2026-11-26

- Overview: a double-click on a column's or row's edge fits its width to its effects (as for the
  first effect), else gives it its even share.
- Overview columns: plugins whose interface is higher than wide, docked one after the other, stand
  side by side and share the column's width (column menu: "Tall plugins side by side", on by
  default); the width fit counts them so.
- Overview widths: columns and rows without a width of their own share the window's width evenly.
  The first effect or rack in an empty one makes it as wide as needed for its effects to fill the
  height up to the mixer – if there is room and their graphics don't get too small; else it keeps
  its even share.
- Overview views built in: All Mixes and All Outputs (every mix's or output pair's rack as a
  column, side by side) and Single Channel Strip (one chain across the whole width as a row, its
  effects side by side). Any column or row can take the full width; a row can show a rack.
- Overview views: save the columns and rows (with their effects and racks) and the mixer half under
  a name, show a saved view again, replace or delete it.
- Overview: rows besides columns – their effects side by side, as high as the space above the mixer
  (or the window's bottom without it), their width dragged like a column's. The mixer half can be
  hidden.
- Rack zoom menu (magnifier): Interface, Controls, or Interface and controls (one below the
  other) per effect and place. Not chosen: the interface where it is shown or first loads, else the
  controls. Interface takes the interface there; Controls frees it for other places (Full).
- Overview: choosing a rack for a column or docking an effect takes its Audio Units' interfaces into
  the column. The mixer half is no longer pushed out of the window, and the window never grows
  higher than the screen.
- "Show interface here" on every Audio Unit in a rack (full and compact) and in an overview column
  whenever that place doesn't show its interface – not only when it is known to be shown
  elsewhere (an interface waiting or put aside had no way to be brought).
- Overview: a docked Audio Unit whose interface is shown elsewhere has a button to bring it here.
- Racks: each rack (window or overview column) is a place of its own for Audio Unit interfaces;
  the compact rack offers "Show interface here" when the interface is shown elsewhere (it hid the
  unit before), the full rack its live preview to click.
- Overview: a rack in a column has its own compact switch (next to its gain staging switch).
- Overview: each docked effect has its own gain staging switch (the strips beside its graphics, for
  it alone), kept with the column.
- Rack: the gain staging switch works in the compact rack too (the strips beside the graphics).
- Overview: each docked effect (and a column's rack) is marked in the color of where it belongs
  (its strip, mix or outputs) – a bar, frame and tint – with a small label top left naming it.
- Racks: the gain staging controls beside each effect (In left, Out right, as in the plugin
  windows) instead of below it; a rack in an overview column has its own switch for them. In the
  overview, plugins grow with the column's width (also in a rack there).
- Overview window (the menu's overview button, Settings → Windows): columns of plugins with their
  graphics on top, the mixer below. Columns are added and removed as you like and hold effects
  dragged in (from the mixer, the effects window, another column) or added with their menu – or a
  whole rack (an output pair's, a source's or a mix's chain). Column widths and the mixer's
  height are dragged at their edges (double-click: usual size) and kept.
- JSFX graphics: a click while the graphics had no size yet (a window being laid out) crashed
  MasterChain (a mouse position that isn't a number); it keeps the last position now.
- Rules for applications (a window of their own: the mixer's "Rules…", the menu, Settings →
  Windows): leave an application out of the stereo mix (it plays as without MasterChain), or put
  it into a mix – or into the stereo mix with settings of its own – as soon as it plays, with a
  saved chain if you like (when its chain is still empty). A rule acts once per launch of the
  application, so taking it out by hand sticks.
- Plugin windows alike across formats (EQ, JSFX, Audio Units): one shared part for the title bar
  buttons (placement controls hideable in all of them), the pair's badge, the tint, the
  placement and ⌘-drag; the gain staging strips come on both sides with the plugin staying where
  it is, and a plugin's own size change keeps the top-left corner – in every window. Each format
  keeps its own ways (JSFX: plugin follows the window size or zooms; Audio Units: zoom; EQ: a
  lighter tint, its controls below).

## 1.7 – 2026-11-25

- Knobs (gain, dry/wet, input gain, …): the scroll wheel or two fingers on the trackpad turn them
  (up = more, ⌥ for fine steps).
- Plugin browser: favorites (a star on each plugin, or its context menu) in their own category
  at the top; one reload button for everything; the Audio Unit options next to the JSFX ones.
- Audio Units (Full): more folders to find them in (Settings → Effects): AUv2 plugins
  (`.component`) there are registered for MasterChain while it runs and listed in the browser
  with the ones macOS knows (AUv3 plugins still come with their app).
- The interface's sample rate changed (in Audio MIDI Setup, by another app): followed live – the
  aggregate device takes it, the engine and plugins follow (Audio Units are loaded anew at the
  new rate). Audio is set up anew only if the aggregate doesn't take it, or a device that is
  only tapped changes its rate.
- Stereo mix "All interfaces": the mixer warns when an application plays to a MasterChain device
  and elsewhere too – the stereo mix takes it whole, so what it sends to the device is in it as
  well (twice: also in the device's mix).
- Renaming a MasterChain device no longer sets audio up anew: renamed in place, nothing changes;
  made anew (macOS doesn't rename aggregate devices in place), its taps take the new device
  live (audio is set up anew only if Core Audio refuses).
- Scenes: saving asks which parts to save (output routing and volumes, output chains, the input
  mixer, what the stereo mix takes, colors, display, windows – remembered); "Load parts" loads
  only some of a scene's parts (the rest stays). Scenes take the sources' input gains along.
- Mixer: an effect's context menu (on its name) opens, bypasses, replaces (the plugin browser)
  or removes it.
- Audio Units (Full): an interface moves between places (effects window, its own window, rack,
  mixer) as it is, without leaving a window: a place that gives it up parks it in an invisible
  window. No new interface is asked for, and the unit isn't loaded anew. (The old way:
  `defaults write de.masterchain.app auMoveInterfaces -bool NO`.)
- Mixer: a gain knob at the start of every application's and input's effect chain (before it,
  for all mixes it is in; double-click: 0 dB) – in the shared engine (`mc_engine_set_source_gains`).
- Mixer: a bypassed chain grays out its effects and their views; a double-click on the empty
  space of a strip's effects opens the plugin browser; effects are dragged by their entry to
  another place, or onto another strip (moved, ⌘ held: duplicated with their current settings).
  The effects window's list takes the same drags (also from and to mixer strips).
- Mixer: longer faders (the space below them was mostly empty); "System output" in the stereo
  mix's menu shows the default device.
- "Unlink stereo pairs" has a chain in front now (menu bar, routing matrix): closed = left and
  right routed together, with a slash = each point on its own (the text then reads "Link stereo
  pairs").
- Audio Units (Full): an interface opened in its own window could vanish everywhere and not come
  back. An interface that was shown is never shown again (iPlug2 plugins such as Analog
  Obsession's crash then); the unit is asked for a new one, and when it gives none (or the closed
  one again), it is loaded anew with its state – a fresh instance gives a new interface, and the
  plugin window opens again with it.
- Renaming with a double-click: a mix's name (mixer, graph) and a MasterChain device's (its
  strip in the mixer, its box in the graph).
- Mixer: what the stereo mix takes is a menu right below its name, like the mixes' outputs menu.
- Spare taps: three dormant taps of no application come with the aggregate. An application
  started later (or first playing) takes one over when it is captured, or when it starts – the
  aggregate's tap list stays, nothing playing drops out. When the tap list changes anyway, they
  are made up again. The mixer's "Audio processes…" shows them as "(spare)".
- Settings window: what belongs to the selected interface is marked – the sections with its
  name in the header (what it starts with, its chains at launch), and a note in Audio on what is
  kept per interface (the outputs' routing, volumes and chains) and what applies to all.
- Fewer audio dropouts: when audio is set up, every running application that uses audio and
  every MasterChain device gets a dormant tap right away (six places stay free). Capturing one
  of them later takes that tap over – the aggregate device isn't reconfigured, also the first
  time. An application started while audio runs gets its dormant tap when it starts (a
  moment later, once for all its processes) – then, not when it is first captured.
- Stereo mix "All interfaces": processes that play only to MasterChain devices are left out of
  it (their devices are captured on their own), checked every two seconds.
- Settings window: the search finds single settings (a list of them with their category; a
  click shows it), "Reset these settings" per category (saved chains, scenes and presets stay),
  and the language (like the system, English, Deutsch – from the next launch; "Restart
  MasterChain" right there).
- Settings: export and import (Advanced) as a settings scene – a scene file with only the
  settings, display settings and colors. Importing it, or loading it from the Scene menu,
  changes only the settings; routing, volumes, chains and mixes stay as they are. "Import
  settings" takes the settings from any scene file too. The Scene menu marks such scenes
  "(settings only)".
- Dry/wet: a plugin's latency that changes later (e.g. a lookahead setting) is followed within
  a second – the dry signal stays in line.
- Menu: "Unlink stereo pairs" next to "Matrix" – route one channel at a time instead of a
  stereo pair (the same switch as in the routing matrix, which was "Set every point on its
  own").
- Menu: the small output matrix in each pair's card goes across – the pair's channels down, the
  stereo mix and up to six mixes across (each with its L and R).
- Plugin windows (JSFX, Audio Unit, EQ): a power button (on/off, bypass) in the title bar,
  left of the outputs' badge.
- Minimal title bars: switching the setting applies it to every plugin window again (a plugin's
  own choice holds until then).
- JSFX plugin windows: a single click no longer counts as a double-click (e.g. ReEQ adding
  points). With the plugin's small view in the mixer open too, both ran its @gfx in turn, and
  the mixer's view told it the button was up; now only the view the mouse is in runs it.

## 1.6 – 2026-11-25

From 1.6 on, the editions Full (`au_support`), Graphics (`jsfx-graphics`) and Basic (`main`)
are built from this code on the Rust foundation (tags `v1.6-au_support`, `v1.6-jsfx-graphics`,
`v1.6-main`); Minimal stays the Swift version (1.0.2).

- Command line: `masterchain quit`, `masterchain restart` (quits and launches again),
  `masterchain restart-audio` (and `masterchain://quit`, `masterchain://restart-audio`).
- The rack with all chains side by side is gone: a rack shows one chain (an output pair's, the
  stereo mix's, a mix's, a mixer source's); the rack button in the menu lists them. A saved
  rack with all chains opens as 1/2's.
- Menu: "Capture" is now "Stereo mix" (what the stereo mix takes); the same choice in the
  mixer, below the stereo mix's outputs, and in the settings. New: "All interfaces" – every
  application, wherever it plays (a global tap).
- Minimal title bars switched off: the title bar's buttons and the outputs' badge go back into
  it, and it is a normal title bar again.
- Mixer: all faders at one height in every strip (the space below them is the same in all:
  the mixes' and the stereo mix's outputs, nothing in the sources').
- Rename the mixes and the MasterChain devices in the mixer (their strips' menus) and in the
  graph (the nodes' menus) too.
- Inputs reach the outputs only through a mix (on macOS): a channel no longer plays an input
  itself. Channels that did (earlier settings, scenes) get a mix of that input ("Input n").
- Routing matrix in two parts: the input routing (applications, inputs and MasterChain
  devices into the mixes and the stereo mix) and the output routing (the stereo mix and the
  mixes onto the outputs).
- Menu: each output pair's card shows a small output matrix (the stereo mix and the first two
  mixes onto its channels) instead of the Off/L/R/L+R buttons; more mixes: the routing matrix.
- Effects: dry/wet per effect (0–100 %, in the gain staging: in the effects window, the racks
  and the plugin windows), saved with chains and scenes, also on Linux (engine:
  `mc_stage_set_mix`). "Out = In" moved to the input side, dry/wet sits with the output.
  The dry signal follows the effect's latency (Audio Units' reported latency, JSFX's
  `pdc_delay`), so dry and wet line up (engine: `mc_stage_set_latency`).
- Plugin windows: a minimal title bar per plugin (the button next to gain staging), instead of
  only the setting for all. ⌘-drag anywhere in a plugin window moves it – where the content
  reaches under a minimal title bar, a plain drag goes to the plugin (e.g. an EQ adds points).
- Glass windows for the mixer, graph, routing matrix and settings windows too (they follow the
  setting like the others).
- Settings: a category "Chains & presets" – what saved chains take along, what each pair starts
  with at launch, the chains', presets' and scenes' folders.
- README: an overview of what MasterChain does.
- Menu: the outputs' routing as one card per output pair – its label and the driver's names,
  what it plays in one line (the stereo mix as L/R, mono or one side, inputs, the mixes on it,
  how many effects its chain runs); below, a row per channel (L/R and its
  number) with its source, and a row of buttons for the input mixes (on: routed to the pair,
  in the mix's color). Pairs that play nothing are dimmed.
- Colors for the mixes and the stereo mix too (the dot in their strip's head; their strips,
  racks and the effects window show it), like the output pairs'. "Distinct colors
  automatically" (menu ⋯, or a color's popover): colors not chosen are spread evenly over all
  output pairs, mixes and the stereo mix, so each looks different.
- Routing matrix (new small window; "Matrix" above the outputs in the menu), as in REAPER:
  the output channels across, grouped by pair, what can play on them down – the stereo mix's
  L and R (both on a channel: L+R), the inputs, the input mixes' L and R. A click sets a pair's
  left and right together (as they are, or swapped; again: off); with "Set every point on its
  own" each point alone – also a mix's (e.g. its left on both channels). ⇄ swaps a pair's left
  and right, the mixes on it included. Mixes keep their points per pair (engine:
  `mc_engine_set_mix_routes`).
- Settings window (⋯ → Settings…, ⌘,): all settings by category in a sidebar – General,
  Audio, Routing & colors, Mixer, Effects & plugins, Racks & windows, Scenes, Advanced – with a
  search; each setting stays where it was too (both places change the same value).
- Audio graph (new window; the graph button in the menu, "Graph…" in the mixer): the audio
  flow from the sources (applications, inputs, MasterChain devices) through the mixes and the
  stereo mix to the output pairs, each node with how many effects its chain runs and its
  color. Drag a source onto a mix to move it there (⌥: add it there too), a mix onto outputs
  to play it there; the nodes' menus take connections away, a double-click opens the effects.
  It grows with the window (up to 250 %); a window smaller than the graph scrolls. The stereo mix is on top of the mixes, marked as always
  there (a lock, a stronger frame; it can't be removed).

## 1.5 – 2026-11-25

### Mixes' own chains

- Each input mix has an effect chain of its own, on the sum of its sources, before its pan and
  fader – in its strip (FX list with power buttons and plugin views, its rack window), in the
  effects window (the new *Mixes* menu), saved with the mixes and with scenes.
- The stereo mix has one too, on all of it (what was captured and the applications with
  settings of their own), before its volume.
- Aux outputs are gone (a pair following another, after that pair's chain): the mixes' and the
  stereo mix's chains do what they were for. Scenes with aux outputs load with each pair on its
  own; the link menu next to the pairs in the menu is no longer there. Also on Linux.

### Mixer and racks

- Mixer: a dB scale beside the faders (+12 … -∞, 0 dB highlighted); the faders' tooltips show
  their value; while one is dragged, its value and the change since it was grabbed (Δ) show right
  above the knob.
- Mixer: the values under the faders and above their knobs with their unit (dB).
- Effects window: the effects in the chain list keep their height (they grew when the list
  had room to spare).
- Mixer: a handle above the pan controls changes the height of all faders together (drag;
  double-click or its menu: the usual 60 % of the panel), kept. The mixes' outputs are below
  their faders.
- Racks for the mixer's strips: a source's effect chain in a rack window of its own (the
  rack button in its FX row, or "Rack…" in its menu), like a pair's – it follows the source
  when the mixes change, reopens at launch and is kept with scenes.
- Racks: plugins fill the rack's width unless set otherwise (also in the mixer sources'
  racks); "Fit to rack" is a choice of its own. Double-click on a plugin's resize handle: back
  to the rack's width.
- Racks: the chains' panels (with their colored frames) fill the rack window's height and grow
  and shrink with the window.
- Racks: resizing a rack window by hand scales its plugins with its width – those at a fixed zoom (their
  zoom changes), and those that fit the rack (their highest size, and the EQ curve's default
  height, per rack). The window no longer jumps back to the plugins' width while it is
  resized; afterwards it gets smaller when the panels don't need its height.
- Racks: the window no longer grows by itself when its content gets higher (it scrolls);
  it only gets smaller when the content needs less.

## 1.4 – 2026-11-25

### MasterChain devices (from `feature-firefox-tabs`, now in the main line)

- Audio devices other applications can play to ("MasterChain Tab 1–4", made in the mixer's
  "MasterChain devices" menu or *Add source*): whatever an application plays to one is
  captured on its own, as a mixer source – an app's output setting (Discord, Zoom, OBS, …), a
  browser tab (with the Firefox extension on `feature-firefox-tabs`). Renamable; strips of
  devices nothing plays to are hidden ("Show idle MasterChain devices").
- More than the standard four (up to 16): "Add a MasterChain device" in the same menu, and
  "Remove" for the added ones; the standard Tab 1–4 stay.

### Mixer and audio

- Fewer audio dropouts when captures change: an application or device no longer captured keeps
  its tap (dormant: not muted, nothing taken from the stereo mix), and a capture of it later
  takes that tap over – also an application moved between the stereo mix and a mix. The
  aggregate device is reconfigured only for something captured for the first time.
- Mixer: power buttons (bypass) for the effects in the strips; the strips' widths can be
  changed by dragging their right edge (double-click or its menu: back to the usual width).
- Mixer: mix names lose spaces at their start and end (taken over on Return or when leaving
  the field; also for names saved before).
- Mixer: JSFX plugins in the strips show their embedded view, as in REAPER's track and mixer
  panels: the plugin draws at the slot's own size and sees `gfx_ext_flags & 1`, so plugins
  that support it draw a compact view (others their usual graphics, at the slot's size).
  ysfx doesn't know `gfx_ext_flags` yet; MasterChain sets it itself (`ysfx/cpp`), a patch for
  ysfx is in `ysfx/upstream`.
- Mixer: smaller strip heads (icon and name), only as high as the name needs; more room for
  the effects below.
- Mixer: the faders (with pan, mute/solo and the value) take at most 60 % of the panel's
  height (was 2/3).
- Mixer: faders move only when dragged by their knob (without jumping to the mouse); a click
  beside the knob does nothing. Double-click: 0 dB.
- Mixer: plugin views on or off per effect and strip (eye button at the effect, or its menu;
  also all of a strip at once), instead of one "Plugin views" switch for the whole mixer.

## 1.3 – 2026-11-24

### Input mixer (new window, like REAPER's mixer)

- Mixes of running applications and the interface's inputs: a vertical strip per source (icon
  and name, its effects with small plugin views, pan, mute, solo, fader with meter), then the
  mix's own strip (name, outputs, pan, mute, solo, fader, meters).
- Applications in a mix are taken out of the stereo mix: each gets a tap of its own (helpers
  included), following live when apps start or quit; captures are added and removed while
  audio runs (no audio restart).
- Effect chains per source: by default one per application or input, shared by all its mixes
  and run once; a mix can give a source a chain of its own, or use another mix's. They work
  like the pairs' chains (in the effects window, automatic gain compensation included).
- A mix never goes to an output directly: any combination of mixes plays on a pair (the mixes
  button next to each pair in the menu, or *Outputs* in the mixer – the same setting), through
  the pair's effect chain like the stereo mix; also on pairs that follow another.
- The stereo mix (formerly "the Mac's mix") as a fixed strip on the right: volume, pan, mute,
  the pairs that play it, and a strip per application playing in it – with meters, and a chain
  and fader of its own once it has settings.
- Drag sources between mixes, or onto the stereo mix to take them out.
- Scenes include the input mixer (mixes, stereo mix, the sources' chains).
- Diagnosis: the audio processes (where each plays), the captures and their channel order.

### MasterChain devices and Firefox tabs

- On the branch `feature-firefox-tabs` (version 1.3.1, tag `v1.3.1-firefox-tabs`): audio devices other
  applications and browser tabs can play to, captured as mixer sources, and a Firefox extension
  that sends a tab to one. The devices are in the main line from 1.4 on.

### Other

- Effects window: a double-click anywhere in the effect list's empty space, a button below the
  last effect, or the context menu adds an effect.
- Menu: wider, so the outputs' names stay readable next to their routing.
- Build: the Rust library is a C module of the Swift package (`Sources/MasterChainRust`), so
  SwiftPM's default build system builds it.
- The Dock icon stays while the effects window or the mixer is open.
- Includes everything from 1.0.2.

## 1.2 – 2026-11-24

- Effect chains run entirely in the shared engine (Rust): gain staging, meters, loudness and the
  automatic gain compensation per chain; Audio Units are called from there.
- The Swift fallback is removed: the Swift mixer, EQ, gain compensation and meters are gone, the
  shared engine is the only audio path. The last version with the fallback is 1.1
  (`v1.1-swift-fallback`).
- Shared test files (`Tests/Fixtures`: a scene, a chain, a REAPER preset library) that the Swift
  and the Rust tests both read, so both versions keep reading each other's files.
- About window: the changelog in a tab of its own, newest version first.
- Includes everything from 1.0.1.

## 1.1 – 2026-11-23

- The shared Rust foundation (`MasterChainRust`, built with cargo):
  - the 10-band EQ from the shared core,
  - the shared engine for routing (with inputs), aux outputs and volume, also used by the Linux
    app,
  - JSFX plugins through the shared host, with ysfx built by cargo; the Mac draws the plugins'
    graphics through ysfx's API.
- The Swift implementation stays as a fallback.
- Build with `make` (`Makefile`, `config.mk`): `make`, `make test`, `make run`, `make install`;
  `install.sh` downloads and runs `make install`.
- cson_edit vendored (`ThirdParty/cson_edit`), so the build needs no access to its repository.

## 1.0.2 – 2026-11-24 (Full)

- Audio Units: an interface is never moved to another view any more – it is closed and a new
  one asked for. Plugins made with iPlug2 (e.g. Analog Obsession's BritChannel) crashed the app
  when their view was shown again.
- Audio Units at quit: audio stops before their states are read; a unit that crashed the app
  then (e.g. Native Instruments' Raum) is left out at quit from the next launch on (its state is
  kept every 30 seconds while running).
- Audio Units: their windows reopen at launch, once the unit is loaded.

## 1.0.1 – 2026-11-24

- Effects window: a power button next to "Chain" bypasses the whole chain (replaces the
  "Bypass chain" checkbox). A bypassed chain is shown in red: power button, "Chain – bypassed",
  the effect list framed and tinted.
- Effects window: the meters toggle (gain staging) also sits next to the chain menu.
- Effects window: MasterChain shows its icon in the Dock while the window is open.
- About window: the changelog in a tab of its own, newest version first.
- Audio Units (Full):
  - Each unit is asked for its interface only once. The interface moves between the places
    (plugin window, effects window, rack, menu). Asking plugins again left places empty or
    crashed some plugins (e.g. Analog Obsession's BritChannel).
  - The place that asked for the interface last on purpose shows it: opening its plugin window
    (also from the rack), "Interface" in the effects window, or a click anywhere on a preview.
    The other places show a live preview with a clearly visible notice.
  - Previews are taken at most once a second for all places together. Drawing a plugin's
    interface off-screen several times a second froze the app (e.g. TDR Kotelnikov).
  - A unit's state is read only after it changed, without rebuilding the chains (fewer
    dropouts). Effect chains are saved with a short delay instead of on every change.
- CI builds the Full edition too.

## 1.0 – 2026-11-23

Tags: `v1.0-minimal`, `v1.0-jsfx-graphics`, `v1.0-au_support`; Basic 1.0 is `v1.0-basic_jsfx`
(an earlier state, on the old `basic_jsfx` branch).

### Output routing

- Menu bar app that plays the Mac's output (a process tap) on any number of output pairs of an
  interface. Per channel: left, right, L+R, off, or one of the interface's inputs (mono).
- Choose whose output is captured as the stereo mix (all apps or one device); saved with scenes.
- Aux outputs: a pair can follow another pair, after its effect chain.
- Volume per pair, optional control with the volume keys.
- Aggregate devices as output use their sub-devices directly. A warning and a button help when
  the system output is an aggregate device.
- Output pairs that are completely off are hidden. The menu shows the first 4 pairs, the rest on
  request. Custom colors per pair.
- Smooth sound right after login.

### Effects

- A stereo effect chain per output pair: the built-in 10-band graphic EQ (vertical faders,
  adjustable Q per band, presets in REAPER's RPL format), and JSFX plugins via ysfx (Basic).
- JSFX: plugin browser with search folders and categories, presets in RPL format (factory
  library and your own).
- JSFX graphics (Graphics): `@gfx` in plugin windows, the effects window, the menu and racks;
  switchable to the sliders; "Reduce graphics load" option.
- Audio Units (Full): factory presets and `.aupreset` files, the plugin's own interface in plugin
  windows, the effects window, racks and the menu, with live previews elsewhere.
- One plugin browser for all formats, REAPER style, for adding and replacing effects.
- Gain staging per effect (input and output gain, meters), "Out = In" level match, automatic gain
  compensation per chain.
- Bypass single effects (power buttons) or the whole chain.
- Effects window in REAPER style: chain list on the left, selected effect on the right.
- Racks (Basic): all plugins of a chain in one window, compact or with controls, zoom per plugin,
  side by side or one per chain.
- Plugin windows: zoom, gain staging strips, minimal title bars, optional glass backgrounds.

### Chains and scenes

- Save and load effect chains (`.msfxchain`), with their windows and rack sizes. Per pair, start
  with the last state or a saved chain.
- Scenes (`.mcscene`): the whole setup (outputs, aux links, volumes, chains, bypass, auto gain,
  colors, capture choice), optionally with window layout and display settings. Launch with a
  scene per interface. ✱ marks changes since a scene or chain was loaded or saved.
- A note when a scene or chain comes from a larger edition (effects not available here).
- Command line and hotkeys: `masterchain://` commands and the `masterchain` tool (load scenes and
  chains, bypass, start and stop, show and hide windows).

### Other

- About window: version, commit, edition, license and third-party licenses.
- English and German interface.
- Install script; CI on all branches.
