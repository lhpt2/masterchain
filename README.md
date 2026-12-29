# MasterChain for modue

A plugin for the [modue](https://modue.com) app that puts MasterChain on a modue control deck, over MasterChain's OSC remote control:

- **MasterChain fader** (Slide): a track's, an output pair's or the master's fader on the motor fader.
- **MasterChain knob** (Spin): the same faders, in steps.
- **MasterChain switch** (keys), and **MasterChain switch with lights** (a key between two LEDs): a mute group, a track's mute or solo, an output pair's mute, or the safety mute. The LEDs light while it is on.

Each widget can also take any of MasterChain's OSC addresses (e.g. `/track/3/pan`) instead of the list. Tracks are numbered as in MasterChain's OSC: each mix, then its sources; mute groups as the mixer lists them.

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

modue plugins can't open UDP sockets, so each OSC message goes out through a one-line `perl` command (perl comes with macOS), and the feedback is read by a `perl` listener on the feedback port. Messages of one fader are merged while one is being sent, so a fast fader move doesn't queue up.
