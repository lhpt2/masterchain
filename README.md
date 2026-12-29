# MasterChain for modue

A plugin for the [modue](https://modue.com) app that puts MasterChain on a modue control deck:

- **MasterChain fader** (Slide): an output pair's, a mix's or a mixer source's fader on the motor fader. The fader moves when the level changes in MasterChain.
- **MasterChain knob** (Spin): the same faders, in steps.
- **MasterChain switch** (keys), and **MasterChain switch with lights** (a key between two LEDs): a mute group, the mute of an output pair, a mix or a source, or the safety mute. The LEDs light while it is on.
- **MasterChain plugin view** (One Touch; small 2 × 2 or wide 2 × 4 cells): a JSFX plugin's own graphics – a loudness meter, say – drawn for the screen at its size. Touches reach the plugin as its mouse.

## Setup

1. In MasterChain: Settings → Remote control → **modue** → *Connect modue control decks*. The port (18763 by default) is opened on this Mac only.
2. Build the plugin (Node.js 20 or later):

   ```bash
   cd integrations/modue
   npm install
   npm run package
   ```

   This makes `masterchain-modue-0.1.0.tgz`.
3. In the modue app: Settings → Plugins → *Upload plugin…*, and choose the `.tgz` file.
4. Put the widgets on your modules and choose in their settings what they control. If you changed MasterChain's port, set the same port in the plugin's settings.

## How it works

The plugin keeps one WebSocket connection to MasterChain (`ws://127.0.0.1:<port>`). MasterChain sends what can be controlled and the faders' positions (ten times a second, only what changed) and, for a plugin view, JPEG frames of the plugin's graphics at the frame rate chosen in the widget. The messages are described in `Sources/MasterChain/System/ModueBridge.swift`.
