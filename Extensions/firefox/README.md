# MasterChain Tabs (Firefox)

Sends a tab's audio to one of the MasterChain devices ("MasterChain Tab 1–4", and up to Tab 16 when added in MasterChain), so MasterChain's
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

The devices are known by their number (MasterChain Tab 1–16), so they can be renamed in
MasterChain (input mixer → *MasterChain devices* → *Rename…*); the popup shows the names the
current site knows them by. A device that is renamed in place keeps working; if macOS makes it
anew under the new name, tabs playing to it stop and choose it again.

A script in the page itself (`page.js`) also sends what isn't an element in the page: media
elements played by scripts without being added to it (`new Audio()`) or inside components
(shadow DOM), and Web Audio (players, games) – what a page connects to an `AudioContext`'s
output goes to the device through a hidden media element while the tab is routed (with a
little more latency). Embedded frames of other sites follow only if Firefox lets them use the
device (the embedding page decides).

## Setup

1. Firefox 128 or newer. In `about:config`: set `media.setsinkid.enabled` to `true`.
2. In MasterChain's input mixer: *Add source* → *Create MasterChain devices*, then add
   "MasterChain Tab 1" (…) to a mix. Check in Audio MIDI Setup that the devices are there.
3. Load the extension:
   - for trying it: `about:debugging` → *This Firefox* → *Load Temporary Add-on…* → choose
     `manifest.json` in this folder (it stays until Firefox quits);
   - for keeping it: Firefox only installs signed extensions (except Developer Edition,
     Nightly and ESR with `xpinstall.signatures.required` set to `false`); `make firefox`
     builds `build/masterchain-tabs.xpi`.
4. Allow it on all sites: `about:addons` → MasterChain Tabs → *Permissions* → *Access your data
   for all websites* (Firefox asks for it with Manifest V3 extensions; without it the extension
   does nothing on the pages).
5. On a page with audio: click the extension's button, choose "MasterChain Tab 1".
