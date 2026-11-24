# MasterChain Tabs (Firefox)

Sends a tab's audio to one of the MasterChain devices ("MasterChain Tab 1–4"), so MasterChain's
input mixer gets the tab as a source of its own – with its own effect chain, level and pan.

## How it works

The extension plays the page's `<audio>` and `<video>` elements on the chosen device
(`HTMLMediaElement.setSinkId`), also elements that appear later (the next video). MasterChain
captures whatever plays to a MasterChain device and mutes it there, so the tab plays only
through its mixes. The toolbar button shows the device's number for the tab.

Firefox lets a site use an output device only after it was chosen in Firefox's own chooser:
the first time per site, a blue box in the page asks for a click, then Firefox shows its
chooser – pick the same device. After that the extension sets it by itself (also after
reloading).

The devices are known by their number (MasterChain Tab 1–4), so they can be renamed in
MasterChain (input mixer → *MasterChain devices* → *Rename…*); the popup shows the names the
current site knows them by. A device that is renamed in place keeps working; if macOS makes it
anew under the new name, tabs playing to it stop and choose it again.

Not covered: sounds that play only through Web Audio (`AudioContext`, e.g. some games and
players – Firefox can't send those to another device yet) and audio elements that are never
added to the page (`new Audio()` without inserting it).

## Setup

1. In Firefox, `about:config`: set `media.setsinkid.enabled` to `true` (Firefox 116 or newer).
2. In MasterChain's input mixer: *Add source* → *Create MasterChain devices*, then add
   "MasterChain Tab 1" (…) to a mix. Check in Audio MIDI Setup that the devices are there.
3. Load the extension:
   - for trying it: `about:debugging` → *This Firefox* → *Load Temporary Add-on…* → choose
     `manifest.json` in this folder (it stays until Firefox quits);
   - for keeping it: Firefox only installs signed extensions (except Developer Edition,
     Nightly and ESR with `xpinstall.signatures.required` set to `false`); `make firefox`
     builds `build/masterchain-tabs.xpi`.
4. On a page with audio: click the extension's button, choose "MasterChain Tab 1".
