# Other surfaces

## Launch
1. The menu bar icon appears at once; until Core Audio answers, the panel shows only "Waiting for
   Core Audio …" with a spinner and "Quit" (nothing can be changed, nothing is saved).
2. Devices, chains and mixes load; if audio ran when quit, it starts again ("Starting…", hourglass
   icon) – set up off the main thread, the UI stays responsive.
3. Windows that were open at quit come back at their places; a launch scene or the pairs' launch
   chains are applied.

## Dock and quitting
The Dock icon is shown only while a main window is open. "Quit" in the Dock / ⌘Q in a window does
what Settings → General says; with "Ask": alert "Keep MasterChain running in the menu bar?" – "Its
windows close; the audio and the menu bar icon stay. (Settings → General: what Quit in the Dock
does.)" – buttons "Keep running" (default) / "Quit", checkbox "Don't ask again". The menu's "Quit"
always quits. Opening the app again (Finder, Spotlight, Dock) shows the overview.

## Volume HUD
A rounded translucent panel (220 × 110) near the bottom centre of the screen when the volume keys
change MasterChain's outputs: speaker icon (30 pt; slashed when muted), the pairs' label, a level
bar, "73 %" or "Muted"; it fades out after ~1 s. The same panel shows short notices (icon +
text), e.g. "Undo: Effects", "Redo: Mixer", safety mute.

## Alerts and dialogs
- Rename (mix, MasterChain device): see components.md (title, field, Rename / Cancel).
- Remove a MasterChain device: "Remove “<name>”?" / "Applications and browser tabs playing to it go
  back to their default output. Mixes keep its strip." / Remove / Cancel.
- Save scene: name + which parts (checkboxes per part); Load parts: the parts the scene holds.
- Save chain / preset / view: a name field.
- File choosers: "Other application…" (rules), "Other JSFX file…", "Add folder…", import/export.

## About window
Title "About MasterChain", resizable. Tabs "About" | "Changelog".
- About: app icon · "MasterChain" (title2 semibold) · "Version 4.0" (secondary) · commit hash
  (caption, monospaced, selectable) · description "Plays your Mac's sound on several outputs of an
  audio interface at the same time – in mixes, with an effect chain and volume per output pair." ·
  edition [box] · "Free software under the GNU General Public License v3" [doc] · link
  "github.com/lhpt2/masterchain" · Divider · "Licenses" (headline): Picker of the bundled licenses
  and the selected text in a scroll area ("No license files found in the app.").
- Changelog: CHANGELOG.md rendered (versions "## 4.0" … as title3, headings, bullets "•"/"◦" by
  level, plain paragraphs secondary), newest first, wrapping at the window's width (long words
  break at their separators) ("No changelog found in the app.").

## Keyboard
| Shortcut | Where | Does |
|----------|-------|------|
| ⌘, | Setup popover | Settings |
| ⌘Z / ⇧⌘Z | anywhere in the app | undo / redo (one history; HUD notice) |
| user-defined (e.g. ⌥⌘Space) | global | overview overlay on/off |
| Esc | overview overlay | hide it |
| Return / Esc | dialogs, plugin browser | default / cancel |
| ⌥ or ⇧ while dragging | faders, knobs | fine |
| ⌘ while dropping | effects, sources | duplicate / also there |
| ⌘-drag | windows with minimal title bars | move the window |
| volume keys | global (Accessibility permission) | volume of the pairs that follow them |

## Accessibility
Every fader, knob, meter and icon button has an accessibility label and value (see
components.md); faders and knobs are adjustable with the keyboard/VoiceOver in steps. Texts follow
the system's language (English, German).
