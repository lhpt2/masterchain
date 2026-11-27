# Settings window

Title "MasterChain Settings"; first size 760 × 520, minimum 640 × 420. Two panes:

```
Split view
  Sidebar: search field "Search settings" (top of the sidebar)
           list of categories (icon + title), single selection
           while searching: section "Found" – each matching setting: its title + its category (secondary); a click opens the category and clears the search
           (categories also match by keywords, in English and German, e.g. "lautstärketasten" → General)
  Detail:  grouped form of the selected category; its last section is always ResetSection
```
**ResetSection**: Button "Reset these settings" ("Back to the defaults (saved chains, scenes and
presets stay)").
**InterfaceHeader** (header of sections that belong to the selected interface): label with a
speaker icon and the interface's name ("no interface"); tip "These settings belong to this
interface; every interface has its own".

Categories (icon): General (gear) · Audio (speaker) · Routing & colors (graph) · Mixer (vertical
sliders) · Effects & plugins (puzzle piece) · Chains & presets (stack) · Windows (3 rects) ·
Scenes (stack) · Advanced (wrench).

## General
- Section "General": Toggle "Launch at login" · Toggle "Volume keys control MasterChain" · Toggle
  "Volume keys also change outputs nothing plays to" ("Off: outputs nothing is routed to (no
  channel, no mix) keep their volume when the volume keys are pressed") · Picker "Quit in the
  Dock": "Ask" | "Close the windows, keep running in the menu bar" | "Quit MasterChain" ("What
  \"Quit\" in the Dock (or ⌘Q in a window) does; the Quit button in the menu always quits") ·
  Toggle "Shortcut for the overview over everything" + **ShortcutRecorder** (a button showing the
  shortcut, e.g. "⌥⌘Space"; click → "Press keys…", the next key combination with a modifier is
  taken) ("The overview as an overlay above every window (like Spotlight), in any application; the
  shortcut or Esc hides it again, as does clicking another app") · Picker "Effects in the menu":
  Compact | List | One plugin (icon + label).
- Section "At launch" (InterfaceHeader): Picker "This interface starts with": "Last state" | every
  scene.
- Section "Language": Picker "Language": System | English | Deutsch; "Takes effect when MasterChain
  is launched again."; Button "Restart MasterChain".

## Audio
- Text (intro): "MasterChain plays on outputs of its own – the channels below, each on an
  interface's channel (or a placeholder). Routing, volumes, chains, scenes and names belong to
  them …"
- **ClockSampleRatePicker**: Picker "Sample rate (clock: <interface>)" – the rates the clock
  interface offers ("48 kHz", "44.1 kHz") ("The interface that gives the clock plays at this rate;
  MasterChain and the plugins follow it") · Toggle "Sample rate changes set audio up anew" ("On
  (safer): a sample rate change – here or elsewhere, e.g. in Audio MIDI Setup – stops audio and
  sets it up anew at the new rate. Off: MasterChain follows …").
- StereoMixCapturePicker titled "New applications come from" (see menu-bar.md).
- Row: "MasterChain plays" / "MasterChain is stopped" · Button "Stop" / "Start". Header "Interface".
- **Real-time** section: Toggle "Real-time mode" + explanation ("A small audio buffer for low
  latency (playing live, monitoring). Meters and plugin graphics then refresh less often …") ·
  [on] Picker "Buffer": "64 – 1.3 ms", "128 – 2.7 ms", … · the running buffer "<frames> – <ms>" ·
  LabeledContent "Plugin latency (longest chain)" + one line per plugin with latency (name: ms) +
  "These plugins delay the sound themselves (lookahead, linear phase …). For the lowest latency,
  choose their low-latency setting or bypass them."
- **Safety** section: Toggle "Mute outputs that go far too loud" · Picker "Limit" (0, +3, +6, +10,
  +12 dBFS …) · explanation ("An output pair whose level goes over the limit goes silent at once –
  feedback or a plugin gone wild can't blow speakers or ears – and stays so until you let it play
  again …").
- **Combined interfaces** (`InterfaceCombinationSection`, edited as a draft): intro text; list of
  member interfaces: "1." · name · "<n> outputs, <m> inputs" (or "not connected") · Toggle "Clock"
  ("The interface whose clock the others follow") · up/down buttons · remove ("Take it out of the
  combination (the combined device's channels on it play nowhere then)"); Menu "Add an interface"
  (other interfaces; "No other interfaces"); Toggle "Also as a device for other applications"
  ("An aggregate device “MasterChain Combined” of the interfaces there …"). While edited: Label
  "Changes not applied yet – audio is set up anew once, when they are." + "Revert" + "Apply"
  (default). Button "Set up from the interfaces in order" ("All channels of the interfaces, one
  after the other (replaces both lists)"). Subsection "Channels of the combined device": two
  columns (**CombinedChannelsColumn** "Outputs: n" / "Inputs: n"): per channel its number · Picker
  "Placeholder (plays nowhere)" | "<interface>: <channel name>" … · remove ("Remove this channel
  (the ones after it move up)"); "Add an output" / "Add an input".
- **Channel names** (`ChannelNamesSection`, header "Channel names of “<device>”"): explanation
  ("Type a name of your own into a channel's field to rename it – it is used in the routing, the
  mixer and the menus instead of the driver's (shown grey). Empty: …"); two columns "Inputs: n" /
  "Outputs: n" with a text field per channel (placeholder = the driver's name or "Output 3");
  Toggle "Write the names to the device too" ("Where the driver gives only standard names …").
- Section "MasterChain devices": count + Button "Create" (when missing) · "Add a MasterChain
  device" · "Rename and remove them in the mixer's menu “MasterChain devices”."

## Routing & colors
- Section "Colors": Toggle "Color by output pair" · Toggle "Distinct colors automatically" · per
  output pair and mix a row: title ("Outputs 1/2", mix name) + its PairColorDot · "Reset colors".
- Section "Outputs in the menu": Toggle "Show all outputs (not only the first 3 pairs)" · Buttons
  "Routing matrix…", "Audio graph…".

## Mixer
Section "Mixer": LabeledContent "New applications go to" + NewAppMixesMenu · explanation
("Applications that start playing without a rule of their own arrive in these mixes – several can
be chosen (also in the rules window). Where they come from (system output, all interfaces, a
device) shows below the first one's name. Where everything else plays (what plays in no mix of its
own) is set in the input matrix.") · Toggle "Show the loudness (LUFS) of mixes and outputs"
("Below the faders: the short-term loudness (EBU R 128, 3 s); the momentary one (400 ms) in its
tooltip") · LabeledContent "Fader height": Slider + "60 %" + "Reset" · "Reset all strip widths" ·
Toggle "Show idle MasterChain devices" · "Input mixer…".

## Effects & plugins
- Section "Effects": Toggle "Show gain staging (input/output gain and meters per effect)" ·
  LabeledContent "EQ curve height in the effects window": Slider 60–300.
- Section "JSFX" (JSFX editions): Toggle "Hide JSFX that don't process audio" · Toggle "Hide
  graphics-only JSFX" · the folders (path, middle-truncated, "Remove") · "Add a JSFX folder…".
- Section "Audio Units" (Full edition): Toggle "Hide Apple's Audio Units" · extra folders
  ("Remove") · "Add an Audio Unit folder…" · explanation ("macOS finds Audio Units in
  /Library/Audio/Plug-Ins/Components and ~/Library/Audio/Plug-Ins/Components …").
- Section "Plugin windows": Toggle "Placement controls in plugin windows".

## Chains & presets
- Section "Saving and loading chains": Toggle "Save the effects' window positions with the chain" ·
  Toggle "Restore the effects' window positions when loading" · Toggle "Save and restore the
  chain's single view (window, layout)" · "Every effect is saved with all its settings, its gain
  staging and dry/wet; bypass and auto gain with the chain."
- Section "At launch" (InterfaceHeader): per output pair a Picker "Outputs 1/2": "Last state" |
  every saved chain; "A scene chosen for launch (General) takes precedence."
- Section "Folders": "Show chains folder" · "Show JSFX presets folder" · "Show Audio Unit presets
  folder" · "Show scenes folder".

## Windows
Section "Windows": Toggle "Glass windows" · Toggle "Minimal title bars" · Toggle "Reduce graphics
load" · Picker "Meters refresh": 5/10/15/20/30/60 fps · Picker "Plugin graphics at most": 10/15/20/
30/60 fps · "Fewer frames leave the Mac more time for the audio. \"Reduce graphics load\" and the
real-time mode lower them further (meters 10, plugin graphics 15)."

## Scenes
Section "Scenes": Toggle "Save and load window layout with scenes" · Toggle "Save and load display
settings with scenes" · "Save scene…" · "Show scenes folder".

## Advanced
- Section "Export & import": "Export settings…" · "Import settings…" · "The settings are saved as a
  scene file that holds only them (and the display settings and colors) – no routing, volumes,
  chains or mixes. Importing, or loading such a scene from the Scene menu, changes only the
  settings; your setup stays as it is."
- Section "Audio": "Restart audio" · "Make all MasterChain devices anew" ("Removes MasterChain's
  devices and creates them again (when applications no longer find them)").
