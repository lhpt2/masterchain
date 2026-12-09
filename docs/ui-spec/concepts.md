# Concepts

What the interface shows. Names in `code` are the model's.

## Signal flow

```
Sources ──▶ Mixes ──▶ Output pairs ──▶ Interface channels
(apps, inputs,   (each: its chain,  (each: its chain, volume,
 devices,         balance, fader,    mute, mono, limiter,
 "Everything      mute/solo, post-   post-fader chain,
 else")           fader chain)       safety mute, delay)
   each source: input gain, polarity, its chain, then level/pan/mute/solo per mix
   a mix can also play into other mixes (after its fader, before their chains)
```

An output pair: chain → volume → brickwall limiter → post-fader chain (a setting puts the
limiter after the post-fader chain, last). A mix: chain → balance/fader → post-fader chain.

Inside a chain the effects run top to bottom: gain in → effect (dry/wet) → gain out. A chain
can be bypassed as a whole and can have automatic gain compensation ("Auto gain").

## Entities

- **Output pair** (`pair`, 0-based; shown "1/2", "3/4", …; a single last channel "5"):
  two channels of MasterChain's own outputs. Has an effect chain, a volume (0–1, shown in %
  in the menu, in dB in the mixer), mute, mono check, "follows the volume keys", a color, an
  optional name from its channels' names ("Monitor L/R", see `outputPairName`).
  Its title is the name with its numbers if there is one ("3/4 Monitor"), else "Outputs 1/2"
  (`outputPairTitle`). Everywhere else the **numbers come first**, the name after them where
  there is room (`entityLabel`/`numberedPairLabel`), shortened where narrow (tabs, matrix
  headers show only the numbers, the name in the tooltip).
  Each pair also has a **post-fader chain** (shown "1/2 post-fader"), a **brickwall limiter**
  (on by default for new outputs, ceiling set per output) and a delay for **delay
  compensation**.
- **Interface / outputs**: MasterChain plays on a *combined device* of one or more audio
  interfaces; its channels are numbered as set up in Settings → Audio (placeholders for missing
  interfaces keep the numbering).
- **Mix** (`InputMix`, id UUID): a group of sources with its own effect chain (on the sum of its
  sources), balance, fader (−60 … +12 dB), mute, solo, the output pairs it plays on and, per pair,
  its four routing points (L→L, L→R, R→L, R→R; "straight" = L→L+R→R, "swapped" = L→R+R→L).
  A mix has a name (empty: "Mix n" by its place). Mixes are ordered (left to right in the
  mixer). At most 16. A mix also has a post-fader chain, can **play into other mixes** (nested
  mixes, routed per channel like outputs), can be in **mute groups** and have **linked faders**
  with other mixes, can be **folded** in the mixer to just its own strip, and can be marked
  **Recall Safe** (a scene leaves it as it is).
- **Source** (`MixSource`, in a mix): kinds
  - application (bundle ID, name) – its audio is captured on its own;
  - input (one channel of the interface, mono) / input pair (stereo);
  - MasterChain device (a virtual audio device other apps or browser tabs play to);
  - **Everything else** (`.others`): what plays in no mix of its own – system sounds, alerts,
    background processes, applications without a strip in any mix (not those a rule leaves out
    of MasterChain). It has no strip in the mixer; it is routed in the input matrix and can be
    in several mixes (one at least).
  Per source in a mix: level (−60 … +12 dB), pan, mute, solo, "linked fader" (moves with the
  same source's linked faders in other mixes). Per source overall: input gain (before its
  chain), polarity invert, its chain (shared by all its mixes, or one of its own per mix).
  At most 32 per mix.
- **New applications**: applications that start playing without a rule of their own get a
  strip in each mix chosen for them (several, one at least) – once per launch of the app.
- **Rule** (per application): leave it out of MasterChain, or put it into a mix when it plays
  (optionally with a saved chain).
- **Chain** (addressed by an integer `chain index`): output pairs `0…`, mixes from
  `mixChainBase`, sources from `sourceChainBase`. Holds up to N effect **slots**.
- **Effect slot**: an effect (10-band EQ, JSFX plugin, Audio Unit, CLAP plugin) with
  bypass, input gain, output gain (±24 dB, 0.5 dB steps), dry/wet (0–100 %), its own state,
  an A/B pair of settings, and – for plugins with an interface – a window.
- **Scene**: the whole setup in one file (`.mcscene`, CSON); parts can be saved/loaded on their
  own (outputs, chains, mixer, capture, colors, display, windows, overview, channel names), or
  loaded without what would restart audio. Loading crossfades levels (setting, off by default);
  outputs and mixes marked Recall Safe are left as they are.
- **Saved chain** (REAPER `.RfxChain`), **preset** (REAPER `.rpl` for EQ/JSFX, `.aupreset` for
  AU, CLAP states); the mixes export as a REAPER track template/project. Settings are a CSON file.
- **Capture ("Redirect from")**: where MasterChain takes the sound of apps from: the system
  output, all interfaces, or one device.
- **Safety mute**: an output pair whose level goes over a limit (default +6 dBFS) goes silent
  until released.
- **Colors**: every output pair and mix can have a color (optional "color by output pair";
  "distinct colors automatically" spreads unchosen ones).
