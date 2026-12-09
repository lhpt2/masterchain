# State and actions (view-model contract)

The UI is a function of this state; every control either reads it or calls one of these
actions. Names follow `RouterModel` and its state groups (`AudioState`, `EffectState`,
`MixerState`, `ViewState`). Any framework needs an observable equivalent: a change redraws
what reads it.

## Audio (`audioState`)

| State | Type | Meaning |
|-------|------|---------|
| `launched` | bool | Core Audio answered and everything is loaded (before: "waiting" panel) |
| `isStarting` / `isRunning` | bool | audio being set up / playing |
| `errorMessage` | text? | one message to read (banner, closable) |
| `devices`, `selectedUID` | list, id | output devices; the selected one (normally the combination) |
| `pairVolumes[pair]` | {level 0–1, muted, followsVolumeKeys, mono} | |
| `safetyMuted` | bit set of pairs | |
| `colorCodePairs`, `distinctColors`, `pairColors` | | colors |
| `systemOutputIsAggregate`, `suggestedSystemOutput` | | warning in the menu |
| `capturing`, `captureUID` | | "Redirect from" |
| `realtimeMode`, `realtimeBufferFrames`, `sampleRateRestarts`, `volumeKeysChangeIdleOutputs` | | settings |

## Mixer (`mixerState`)

`inputMixes` (ordered list of mixes with their sources), `sourceChains`, `sourceInputGains`,
`invertedSources`, `newAppMixIDs` (where new applications arrive), `dockedMixID`,
`mixerTab` (mixer|matrix|graph|rules), `mixerShowsOutputs`, `mixerShowsLoudness`,
`mixerFaderShare` (share of a strip's height for the fader part, default 0.6), strip widths.

## Effects (`effectState`)

Chains per index, EQ profiles, `showGainStaging`, JSFX folders and filters, saved chains,
launch chains, A/B states, window-with-chain options.

## View (`viewState`)

`menuEffectsMode` (compact | list | one plugin), `effectsDetailMode` (interface | controls | both – the effects window's tabs for every plugin), `glassWindows`, `reduceGraphics`,
`minimalTitleBars`, meter/graphics frame rates, `clips` (pairs/mixes whose clip lamp is lit),
open window states, rack placements, overview columns and saved views.

## Live values (polled, not stored)

| Value | Rate | Source |
|-------|------|--------|
| Output, mix, source, capture peak meters (L/R, linear) | 30 Hz (10 Hz reduced) | engine, "take since last call" |
| RMS per channel/mix | with the meters | ~300 ms window |
| Loudness momentary (400 ms) / short-term (3 s), LUFS | with the meters | EBU R 128 |
| Effect in/out meters | 30 Hz | per slot |
| Chain latency (ms) | 1 Hz | sum of the plugins' latencies |
| Auto gain correction (dB) | with the meters | per chain |
| Idle MasterChain devices, running apps | 2 s | Core Audio processes |

## Actions (grouped)

- **Audio**: `start()`, `stop()`, `toggleRunning()`, `refreshDevices()`, `releaseSafetyMute(pair?)`,
  `useSuggestedSystemOutput()`, `relaunch()`, `resetDropouts()`, fallback interface, delay
  compensation (`setLatestOutputAsReference()`, `alignInterfaceDelays()`), backup
  (`createBackup()`, `restoreBackup()`).
- **Outputs**: `updateVolume(pair, change)`, `apply(routingPreset)` (on the mixes that play
  everything else: stereo on all pairs | only 1/2 | mono on all | off), `swapChannels(ofPair)`;
  per output: mono, limiter (`limitDB`), follows volume keys; `setRecallSafe(on, key)`.
- **Mixes**: `addMix()`, `removeMix(id)`, `moveMix(id, by)`, `moveMix(id, before)`,
  `updateMix(id, change)` (name, volume, pan, mute, solo, outputs, routes),
  `setMix(index, onPair, on)`, `setMixRoutes(index, onPair, bits)`,
  `setNewAppMix(id, on)`, `setPlaysEverythingElse(id, on)`, `dockedMixID = id|nil`,
  `setRoutes(intoMix:)` (nested mixes), `setCollapsed(mix)` / `setAllMixesCollapsed(on)`,
  groups (`addGroup(mute|link, with)`, `updateGroup`, `toggleMember`, `removeGroup`),
  `touchMix(id)` (the Effects tab follows), REAPER export/import of the mixes.
- **Sources**: `addSource(kind, to: mix)` (refuses inputs that would feed back),
  `removeSource(id, from)`, `moveSource(id, from, to)`, `copySource(source, to)`,
  `setGainLinked`, `setSourceInputGain(db, chainKey)`, `invertedSources` toggle,
  `setChain(key|nil, newOwn, for source, in mix)`.
- **Effects**: `addEffectWithBrowser(to chain)`, `replaceEffectWithBrowser(slot, chain)`,
  `addEQ(to)`, `removeSlot`, `moveSlot(by)`, `transferSlot(slot, from, to, before, copy)`,
  `updateSlot(slot, change)` (bypass), `setGain(input|output, slot)`, `setWet`,
  `openEffect(slot)`, `openJSFXGraphics(slot)` (its window), `showEffectsEditor(pair, slot)`,
  `reloadPlugin`, `revealPlugin` (its file / bundle / presets folder in the file manager), presets (`apply…Preset`, `save…Preset`, `delete…Preset`), A/B switch,
  `saveChain`, `loadChain(url, into, append)`, `deleteChain`, launch chains; post-fader chains
  (`postChain(pair)`, `mixPostChain(mix)`; move/duplicate between pre and post); `useOtherFormat(slot)`;
  preset libraries (`importPresetLibrary`, `exportPresetLibrary`); CLAP (`addCLAP`, `replaceWithCLAP`).
- **Windows**: `showMixer(tab)`, `showRoutingMatrix()`, `showGraph()`, `showRules()`,
  `showEffectsEditor()`, `showRack(pair|key)`, `showSourceRack`, `showMixRack`,
  `showOverview()`, `showSettings()`, About.
- **Scenes**: `saveScene()`, `loadScene(url, withoutRestart)`, `loadSceneParts(url)`, `deleteScene(url)`,
  `setStartupScene(name|nil)`, `revealScenesFolder()`.
- **Remote control**: OSC (REAPER's addresses, pattern files), MIDI learn (`learnMIDI(address)`,
  `forget`), feedback to controllers.
- **Undo/redo**: one history over routing, volumes, chains, EQ, mixes (⌘Z / ⇧⌘Z); a short
  notice (HUD) names what was undone.
