# MasterChain for modue

A plugin for the [modue](https://modue.com) app (version 1.0.0; needs MasterChain 8.4 or later) that puts MasterChain on a modue control deck, over MasterChain's OSC remote control:

- **MasterChain fader with lights** (Slide and its LEDs): a track's, an output pair's or the master's fader on the motor fader (the master: everything ticked for the volume keys in MasterChain, each moving by the same amount) – or the one chosen on One Touch's screen. The LEDs light as high as the fader stands, coloured by level (green, yellow, red) or in the fader's colour. At 0 dB (unity gain) the top lit LED – or all lit ones – turns white (or a colour of your choice; it can be turned off). Each LED strip has its own settings too: which fader it follows (the one chosen on the screen unless set) and its colours.
- **MasterChain fader select** (One Touch, one cell): a button for a fader, with its name and colour from MasterChain (until MasterChain sends them: the list's name and the colour set on the button); a tap makes Slide move it, a double tap sets it to 0 dB (not for the master of the volume keys). The button of the fader Slide moves is lit.
- **MasterChain fader select with lights** (a key between two LEDs, e.g. on Click; or **MasterChain fader select key** alone): the same on a key. The chosen fader's LEDs light in its colour, the others dimmed.
- **MasterChain mute (chosen fader)** (One Touch: one cell, or *wide* two cells across, or *tall* two cells high): the mute of the fader Slide moves – or its solo, or both side by side (left mute, right solo); it changes with the choice, shows its name and lights while muted or soloed. Outputs and the master have no solo: for them the whole button mutes.
- **MasterChain window** (a key) and **MasterChain window button** (One Touch, one cell): opens a MasterChain window – the overview, the mixer window at a tab (Mixer, Matrix, Effects, Graph, Rules), the effects window, the settings – and closes it again when it is open (the mixer window: when it shows that tab) – or runs any `masterchain://` command typed in (e.g. `scene?name=Live`). This goes through macOS's `open`, not OSC.
- **MasterChain mute group** (One Touch, one cell): a button for a mute group, lit while it is muted; a tap switches it.
- **MasterChain knob** (Spin): the same faders, in steps.
- **MasterChain switch** (keys), and **MasterChain switch with lights** (a key between two LEDs): a mute group, the master's mute (everything ticked for the volume keys), the mute or solo of the fader Slide moves (it follows the choice), a track's mute or solo, an output pair's mute, or the safety mute. The LEDs light while it is on.

Each widget can also take any of MasterChain's OSC addresses (e.g. `/track/3/pan`) instead of the list. Tracks are numbered as in MasterChain's OSC: each mix, then its sources; mute groups as the mixer lists them. Once MasterChain sends feedback, the lists show its names next to the numbers ("Track 2 · Mic").

MasterChain sends feedback (names, levels, colours) for every track, unless *Feedback for tracks* in its OSC settings limits it.

## Setup

1. In MasterChain: Settings → Remote control → **OSC**: on, port 8000 (or another). For motor faders and LEDs that follow MasterChain, set *Send feedback to* `127.0.0.1`, port 9000.
2. Build the plugin (Node.js 20 or later):

   ```bash
   cd integrations/modue
   npm install
   npm run package
   ```

   This makes `masterchain-modue-0.1.0.tgz`.
3. In the modue app: Settings → Plugins → *Upload plugin…*, choose the `.tgz` file, and allow it to run commands (it needs that for UDP, see below).
4. If your ports differ, set them in the plugin's settings. Put the widgets on your modules and choose what they control.

## How it works

modue plugins can't open UDP sockets, so each OSC message goes out through a one-line `perl` command (perl comes with macOS), and the feedback is read by short-lived `perl` listeners on the feedback port that overlap, so no message is lost between them. Messages of one fader are merged while one is being sent, so a fast fader move doesn't queue up.

## License

MIT, see [LICENSE](LICENSE). MasterChain itself is GPL-3.0.
