# Changelog

## Unreleased

## 1.0.1 – 2027-01-01

- Slide's LEDs and the motor fader no longer jump back while the fader moves: MasterChain's late feedback for a fader moved here is ignored for 1.2 s after its last move (then asked for once). The same for Spin's knobs and the 0 dB double tap.
- Feedback from MasterChain arrives sooner: the listener runs 0.3 s every 150 ms (was 0.6 s every 300 ms), so at most about 0.45 s after a change.
- A LICENSE file (MIT).

## 1.0.0 – 2026-12-30

Needs MasterChain 8.4 or later (OSC refresh, colours, the volume keys as one fader, window toggles).

- First version: MasterChain faders on Slide and Spin, switches (mutes, solos, mute groups, safety mute) on keys with their LEDs, over OSC.
- Window buttons close the window when it is already open (MasterChain from this version on).
- Double tap or double press on a fader select: the fader to 0 dB.
- Slide's LEDs mark 0 dB.
- Fixed: mute and solo of the chosen fader showed the previous fader's state after a switch.
- Fixed: touch buttons kept the last state's colours.
- Key for the master's mute (everything ticked for the volume keys).
- Keys for the mute or solo of the chosen fader, with LEDs.
- Window buttons (keys and One Touch): the overview, the mixer window at a tab, the effects window, the settings, or any masterchain:// command.
- Button for the chosen fader: mute, solo, or both side by side.
- Mute button for the chosen fader in two more sizes (two cells wide, two cells high), with the name large.
- Lists show MasterChain's names next to the numbers.
- The master controls everything ticked for the volume keys in MasterChain (MasterChain from this version on).
- One Touch: mute button for the chosen fader.
- Fader select on keys (Click and others), with LEDs in the fader's colour.
- Select buttons and Slide's LEDs take the fader's colour from MasterChain; the colour set on a button is used until MasterChain sends one.
- Fixed: select buttons kept showing the master; taps reached both kinds of buttons; Slide's LEDs stayed dark.
- Buttons light up while touched.
- Asks MasterChain for all levels when it starts (`/masterchain/refresh`, MasterChain from this version on).
- Feedback without gaps: listeners overlap, and feedback arrives within about half a second.
- One Touch: mute group buttons, and fader select buttons choosing what Slide moves.
- Slide's LEDs show the fader's height, coloured by level or in the fader's colour.
