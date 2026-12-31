# Konzept: Jedes Interface mit eigenem Ausgabestrom („own aggregate“)

Ziel: Ein Interface, das sich abmeldet (Bluetooth-Lautsprecher aus, USB-Kabel gezogen), unterbricht
nur seine eigenen Ausgänge. Alle anderen spielen ohne Pause weiter. Dasselbe gilt, wenn eines
hinzukommt.

## 1. Heute

```
Apps ─► Prozess-Taps ─┐
Interface-Eingänge ───┼─► privates Aggregatgerät „MasterChain“ ─► ein IOProc ─► Engine ─► outOutput
                      │   (Taps + alle Ausgabe-Interfaces,            (render, Rust-Engine,
                      │    ein Takt, Drift-Ausgleich durch macOS)     Delays, ChannelMaps.fold)
```

- `StereoRouter_Setup.swift`: `createAggregate` legt **ein** privates Aggregatgerät an. Es enthält
  die Ausgabe-Interfaces (oder die Interfaces der Kombination) und alle Taps. `startIO` hängt
  **einen** IOProc daran: Eingang (Taps, Interface-Eingänge) und Ausgang (alle Interfaces) im
  selben Aufruf.
- macOS gleicht die Taktabweichung der Interfaces aus (`kAudioSubDeviceDriftCompensationKey`).
- Meldet sich ein Interface ab, ändert macOS die Zusammensetzung des Aggregatgeräts. Dabei hält es
  den I/O für **alle** Geräte darin an. MasterChain bemerkt das (`deviceListChanged`) und baut
  alles neu auf (`start()`). Daher kommt die hörbare Pause.

## 2. Neu: Engine-Takt und Ausgabeströme getrennt

```
                       ┌──────────────── Engine-Takt ────────────────┐
Apps ─► Prozess-Taps ─►│ Tap-Aggregat (nur Taps, kein Interface)     │
                       │   IOProc: render → Engine → Delays          │
                       │   → schreibt pro Interface in einen Ring    │
                       └───────┬──────────────┬──────────────┬───────┘
                               │ Ring A       │ Ring B       │ Ring C   (lock-free, SPSC)
                               ▼              ▼              ▼
                      IOProc Interface A  IOProc B       IOProc C (Bluetooth)
                      (Resampler, eigener (eigener Takt) (eigener Takt, eigene Latenz)
                       Takt)
```

1. **Tap-Aggregat**: Ein privates Aggregatgerät nur mit den Taps, ohne Ausgabe-Interface. Sein
   IOProc ist der **Engine-Takt**. Er macht alles, was der IOProc heute macht, bis einschließlich
   `OutputDelays`. Statt in `outOutput` faltet er die Kanäle (`ChannelMaps`) aber in **einen
   Ringpuffer pro Interface**.
2. **Ein IOProc pro Ausgabe-Interface** (`AudioDeviceCreateIOProcIDWithBlock` direkt auf dem
   Gerät, kein Aggregat). Jeder liest seinen Ringpuffer, gleicht die Taktabweichung mit einem
   **adaptiven Resampler** aus und schreibt in die Ausgänge seines Geräts.
3. **Interface-Eingänge** (Mixe aus Mikrofon/Line-In): umgekehrt. Ein IOProc pro
   Eingabe-Interface schreibt über einen Resampler in einen Ring, den der Engine-Takt liest.
4. **Ein Interface meldet sich ab**: Nur sein IOProc endet, sein Ring wird verworfen. Seine
   MasterChain-Kanäle laufen in der Engine weiter (Meter, Post-Fader-Ketten), werden aber nicht
   abgespielt, wie heute die Platzhalter. Die Fallback-Regel („alles auf das Fallback-Interface“)
   bleibt als Option. Sie greift dann ohne Neustart, weil nur die Kanalzuordnung des Rings wechselt.
5. **Ein Interface kommt (wieder)**: IOProc anlegen, Ring vorfüllen, starten. Für alle anderen gibt
   es keinen Neustart.

### Offene Frage zuerst prüfen: Tap-Aggregat ohne Interface

Ob ein Aggregatgerät nur mit Taps zuverlässig läuft und woher es dann seinen Takt nimmt, ist
**nicht sicher**. Apples Beispiele nehmen das Ausgabegerät als Hauptgerät dazu. Das wird in
Phase 0 geprüft. Falls es nicht geht, gibt es zwei Auswege:
- **Ein stabiles Gerät als Taktgeber im Tap-Aggregat**: das eingebaute Gerät des Macs oder ein
  MasterChain-eigenes virtuelles Gerät. Es wird nie abgetrennt und nur als Takt genutzt, nicht als
  Ausgang.
- **Engine-Takt = das „Haupt-Interface“** (der heutige Takt in den Einstellungen) mit Taps. Fällt
  genau dieses aus, gibt es weiterhin einen Neustart. Alle anderen laufen durch.

## 3. Die Bausteine

### 3.1 Ringpuffer (Rust, `engine` oder neues Modul `clockbridge`)
- Single-Producer/Single-Consumer, lock-free, ohne Allokation im Audio-Thread, interleaved
  Float32, Kapazität z. B. 8 × größter Puffer.
- Füllstand als atomarer Zähler. Den liest der Ausgabe-IOProc für die Taktregelung.
- In Rust, damit die Linux-Seite es bei Bedarf mitnutzen kann (dort gleicht heute PipeWire aus).

### 3.2 Adaptiver Resampler (Rust): die Crate `rubato`

Ergebnis der Suche nach fertigen Rust-Resamplern:

| Crate | Stand | Für Takt-Drift? | Bemerkung |
|---|---|---|---|
| **rubato** 5.1.1 | Dez. 2026, aktiv, ~18 Mio. Downloads, MIT/Apache-2.0 | **ja** | `Async::new_sinc` (Qualität wie FFT) und `Async::new_poly` (billig). Verhältnis jederzeit änderbar (`set_resample_ratio_relative`, mit Rampe). Echtzeitfest über `process_into_buffer` (keine Allokation). Dazu `Slip` für reine ppm-Drift ohne Resampling (Frame einfügen/weglassen mit Überblendung) |
| samplerate 0.2.4 | 2021, Bindung an libsamplerate (C) | ja | Gute Qualität, aber C-Abhängigkeit und seit Jahren unverändert |
| speexdsp-resampler 0.1.0 | 2022, Rust-Port von Speex | ja (`set_rate_frac`) | Für Sprache gedacht, kaum gepflegt |
| dasp_interpolate 0.11 | 2020 | nur bedingt | Interpolator ohne geregeltes Verhältnis, nicht mehr gepflegt |

**Entscheidung: rubato**, nichts selbst schreiben.
- Ausgabe-IOProc: `Async` mit `FixedAsync::Output`. Die Ausgabe hat die feste Puffergröße des
  Geräts, die Eingabe aus dem Ring schwankt um das Verhältnis.
- Standard `new_sinc` mit kurzem Filter (Qualität). Bei vielen Interfaces oder schwachen Macs
  `new_poly` als Einstellung.
- Regelung: Zielfüllstand des Rings, z. B. 2 Puffer. Ein PI-Regler setzt einmal pro Aufruf
  `set_resample_ratio_relative(1 + korrektur, ramp: true)`, Korrektur begrenzt auf ±0,1 %.
- Verschiedene Abtastraten (Bluetooth 48 kHz, Engine 44,1 kHz): Grundverhältnis × Korrektur im
  selben `Async`.
- Gleiche Nennrate und nur ein paar ppm Abweichung: `Slip` wäre billiger und verzögerungsfrei.
  Erst mit Messwerten aus Phase 0 entscheiden, ob sich der zweite Pfad lohnt.

### 3.3 Swift: `InterfaceStream` pro Interface (`MasterChainAudio/InterfaceStreams.swift`)
- Hält Geräte-ID, IOProc-ID, Ring, Resampler-Zustand, Kanalzuordnung (Teil von `ChannelMaps`).
- `start()` / `stop()` unabhängig von den anderen.
- Beobachtet `kAudioDevicePropertyDeviceIsAlive` und `kAudioDevicePropertyNominalSampleRate`
  seines Geräts. Daraufhin hält es nur sich selbst an oder baut nur sich selbst um.

### 3.4 Änderungen am Bestehenden
- `createAggregate`: ohne Ausgabe-Interfaces (Variante „nur Taps“) oder nur mit dem Taktgerät.
- `startIO`: Ende des IOProc. `ChannelMaps.fold` schreibt in die Ringe statt in `outOutput`.
- `deviceListChanged`: Für Ausgabe-Interfaces gibt es kein `start()` mehr, nur noch
  `OutputStreams` anpassen. Ein Neustart nur noch, wenn sich die Taps oder der Engine-Takt ändern.
- `InterfaceCombination` (das öffentliche Aggregatgerät für andere Apps) braucht MasterChain für
  sich selbst nicht mehr. Die Kanalliste der Kombination bleibt aber das Modell für die Zuordnung
  der Kanäle.
- `HardwareVolume`, `DelayCompensation`, Meter: unverändert, sie arbeiten pro Kanal/Interface.

## 4. Latenz

- Jedes Interface bekommt zusätzlich die Zielfüllung seines Rings, etwa 2 Puffer: bei 256 Frames
  und 48 kHz ≈ 10 ms. Heute gleicht macOS im Aggregatgerät aus, das kostet auch Puffer, aber
  weniger.
- Bluetooth-Geräte haben ohnehin 100–200 ms. Heute zieht ein Bluetooth-Gerät im Aggregatgerät
  **alle** Interfaces mit oder läuft gegen sie versetzt. Neu bleibt seine Latenz bei ihm. Den
  Versatz zwischen den Interfaces gleicht die vorhandene Delay-Kompensation aus. Sie kann die
  gemeldete Gerätelatenz (`kAudioDevicePropertyLatency` + `SafetyOffset` + Ringfüllung) als
  Vorschlag übernehmen („Automatisch ausrichten“).
- Zielfüllung als Einstellung (sicher / niedrig), Standard sicher.

## 5. Risiken

| Risiko | Gegenmaßnahme |
|---|---|
| Tap-Aggregat ohne Interface läuft nicht | Phase 0. Ausweg Taktgerät (Abschnitt 2) |
| Resampler hörbar (Phasenschwankung zwischen Interfaces) | Langsame Regelung, Sinc-Qualität, Messung mit Sinus über zwei Interfaces |
| Ring läuft leer/über (Xruns) bei Last | Füllstand überwachen, Zähler in der Statuszeile wie heute die Dropouts, Neu-Ausrichten statt Knacken (kurzes Ein-/Ausblenden) |
| Mehr Echtzeit-Threads (einer pro Interface) | Nur die Ringe sind geteilt, keine Locks. Last messen |
| Audio Units mit Seitenkette/Eingängen | Unverändert, sie laufen im Engine-Takt |
| Eigenes Verhalten bei gleicher Hardware wie heute | Als Einstellung einführen: „Jedes Interface einzeln ansteuern (Test)“. Das alte Aggregat bleibt Standard, bis das neue erprobt ist |

## 6. Phasen

0. **Machbarkeit**: `Tools/own-aggregate-probe/main.swift` (eigenes Programm, nicht in der App).
   Tap-Aggregat ohne Interface (oder mit `--clock`) plus je ein IOProc direkt auf zwei oder mehr
   Interfaces, Ring ohne Resampler, jedes Interface mit eigenem Testton. Ein Interface abziehen:
   Spielt das andere weiter? Die Ausgabe pro Sekunde zeigt Aufrufe, Füllstand, Unter- und Überläufe.
   Der Füllstand zeigt auch, wie stark die Takte auseinanderlaufen.
1. **Rust**: Ring und adaptiver Resampler mit Tests (Drift ±200 ppm, Ratenwechsel 44,1↔48 kHz,
   Füllstand stabil, kein Knacken bei Unterlauf).
   **Erledigt**: `engine/src/clockbridge.rs` (`bridge()` → `BridgeIn::write`, `BridgeOut::read`).
   - Ring: `rtrb`; Resampler: rubato `Async` (Sinc 64 Taps oder kubisch), 64 Ausgabeframes je Schritt.
   - PI-Regler einmal pro Interface-Aufruf, Korrektur höchstens ±0,2 %, Einschwingen etwa 5–10 s.
   - Wichtig: Beide Seiten geben die Host-Zeit mit. Der Füllstand springt sonst bei jedem
     Engine-Puffer und zeigt eine Sägezahnkurve, deren Phase genau mit der Drift wandert; der
     Regler jagte ihr hinterher. Mit der Zeit seit dem letzten Schreiben zählt der Regler die
     inzwischen „fälligen“ Engine-Frames mit.
   - Unterlauf: Ausblenden über 256 Frames mit dem Rest im Ring, danach Ring und Resampler leeren,
     wieder Füllen bis zum Ziel, Einblenden.
   - Tests: Drift −200/0/+200 ppm bei 48→48, 48→44,1 und 44,1→48 kHz (kein Unter-/Überlauf,
     Korrektur trifft die Drift auf 30 ppm), Sinc sauber, Pause der Engine ohne Knacken.
   Phase-0-Ergebnis (Mac): Tap-Aggregat ohne Interface läuft (48 kHz, ~94 Aufrufe/s). Abziehen
   eines Bluetooth-Geräts: der eingebaute Lautsprecher spielt ohne Aussetzer weiter. Ohne
   Resampler lief der Ring des 44,1-kHz-Geräts voll (erwartet).
2. **Swift**: `InterfaceStreams`, Umbau von `startIO`/`createAggregate` hinter der Einstellung, nur
   Ausgänge.
   **Umgesetzt (nicht kompiliert)**: Einstellung „Interfaces with their own clock“ (Settings →
   Audio, `audio.own_output_streams`), nur mit kombinierten Interfaces und mindestens einem davon
   vorhanden.
   - `createAggregate(onlyTaps:)`: Aggregat nur aus Taps, ohne Interfaces.
   - `render`: Engine-Ausgänge in eigene Puffer (`ChannelMaps.scratch`, wie beim Falten), Länge des
     Zyklus aus den Tap-Eingängen.
   - IOProc der Engine: nach der Delay-Kompensation `InterfaceStream.push` je Interface (verschränkt
     in die Brücke, Host-Zeit aus `inNow`).
   - `InterfaceStream` (`MasterChainAudio/InterfaceStreams.swift`): eigener IOProc je Interface, liest aus der
     Brücke und verteilt auf die Streams des Geräts; Zielfüllstand zwei Puffer, mindestens 5 ms.
   - Stopp: erst das Aggregat, dann die Interfaces, dann die Brücken freigeben.
   - Noch nicht: Interface-Eingänge (Phase 4), Neustart beim Abziehen bleibt bis Phase 3,
     Statusanzeige (Phase 5).
3. **Geräte kommen und gehen**: `deviceListChanged` ohne Neustart, Fallback ohne Neustart.
   - Umgesetzt: Die Engine liest ihre Streams aus einer festen Tabelle (`StreamTable`, ein
     Zeiger pro Platz, ohne Lock im Audio-Thread). Ändert sich, welche Interfaces der Kombination
     da sind, baut `StereoRouter.updateOutputStreams` auf der Setup-Queue nur deren Streams ab
     (aus der Tabelle, 100 ms warten, IOProc stoppen, freigeben) oder neu auf (IOProc starten,
     eintragen) – mit dem Füllziel und der Engine-Rate vom Start. Ein Interface, das mit neuer
     Device-ID zurückkommt, bekommt einen neuen Stream.
   - Fallback ohne Neustart: Ist kein Interface der Kombination da, spielt `StereoRouter.standIn()`
     (Fallback-Interface, sonst Systemausgabe) über einen eigenen Stream (`fold`: alle
     Engine-Ausgänge reihum auf seine Kanäle, addiert); er geht, sobald eines zurück ist.
     Das Füllziel ist mindestens 512 Frames groß, damit später kommende Interfaces passen.
   - Systemausgabe wechselt (abgezogen): `StereoRouter.followSystemOutput` setzt die Beschreibung
     des Haupt-Taps und der App-Taps live auf das neue Gerät, ohne Neustart. Neustart nur, wenn
     Core Audio ablehnt. Ändert sich dabei die Kanalzahl der Taps (4-Kanal-Interface → 2-Kanal-
     Gerät), übernimmt `adoptTapWidths` die neuen Breiten und das Eingangslayout live (auch der
     Tap-Format-Listener tut das statt eines Neustarts). Jede Tap-Änderung lässt Core Audio das
     Aggregat neu einrichten (kurze Aussetzer): nur Haupt-Tap und belegte App-Taps folgen.
   - Besser: „MasterChain System“ (`MasterChainDevices.systemUID`, immer angelegt, nicht
     löschbar, keine eigene Quelle) wird beim Start Systemausgabe (Einstellung, Standard an); die
     vorherige kommt beim Beenden oder Abschalten zurück. Abziehen ändert die Systemausgabe dann
     nicht mehr, die Taps bleiben, wie sie sind.
   - Rate, Puffer oder Kanäle eines Interfaces ändern sich im Lauf: Jeder Stream beobachtet sein
     Gerät (`InterfaceStream.watch`); 0,3 s nach der letzten Meldung macht `StreamsOutput.sync`
     die Streams neu, die nicht mehr passen (`isCurrent`). Braucht ein größerer Puffer mehr
     Füllung, wächst das Füllziel und alle Streams werden neu gemacht (gleiche Füllung für alle).
     Die Engine läuft weiter, die Latenzen werden neu gemessen.
4. **Interface-Eingänge** über denselben Weg.
   - Umgesetzt: Jeder `InterfaceStream` hat für die Eingänge, die die Kombination nutzt, eine
     zweite Brücke in Gegenrichtung (Interface-Rate → Engine-Rate, gleiche Füllung umgerechnet).
     Der IOProc des Interfaces schreibt hinein; die Engine holt sie vor jedem Zyklus mit
     `AudioOutput.pull` in einen Puffer pro Kombinations-Eingang (`ChannelMaps.ownInputs`, vorher
     genullt: fehlende Interfaces sind still). Eingangslatenz = Füllziel.
5. **Latenz**: automatische Ausrichtung als Vorschlag für die Delay-Kompensation, Statusanzeige
   (Füllstand, Resampler-Verhältnis pro Interface).
   - Umgesetzt: „Align“ der Delay-Kompensation nutzt die Latenz jedes Interfaces mit Stream
     (Gerätelatenz + Safety Offset + sein Puffer, in Engine-Frames); neu gemessen, wenn Streams
     kommen oder gehen. Status pro Interface: ganze Latenz, Füllstand/Ziel, Puffer, ppm,
     Aussetzer, „(fallback)“; dazu eine Zeile für die Eingänge (Latenz, Füllstand, ppm, Aussetzer). Sicherheitsabstand als Einstellung (sicher: 4 ms + mindestens
     512 Frames; niedrig: 1 ms, kein Mindestpuffer).
6. **Erprobung**, dann Standard. Das alte Aggregat bleibt als Rückfall.
   **Erledigt**: eigene Streams sind standardmäßig an (`Stored.bool(Keys.ownOutputStreams, true)`),
   nicht mehr „experimentell“; aus = das eine Aggregat wie bisher.

7. **Neustart ohne Abbruch der Ausgänge**: `stop(keepingStreams:)` lässt beim Neustart die
   Streams laufen (`keptStreams`); `buildDevices` übernimmt sie, wenn Kombination und Engine-Rate
   gleich bleiben. Die Brücken blenden in der Lücke aus und danach wieder ein. Ein echtes
   Überblenden zweier Abgriffe ginge nur mit zwei Engines (Plugins doppelt) – nicht vorgesehen.

## 7. Was ausdrücklich nicht dazugehört

- Linux: PipeWire gleicht dort schon pro Gerät aus. Die Rust-Bausteine sind trotzdem nutzbar.
- Die Clock-Einstellungen bleiben, bestimmen aber nur noch den Engine-Takt (bzw. das Taktgerät).

## Structure

`MasterChainAudio/AudioOutput.swift`: `protocol AudioOutput` (prepare, start, push from the audio thread, devicesChanged, stop, streams). `AggregateOutput` plays through the aggregate device; `StreamsOutput` holds the `StreamTable` and syncs it with the interfaces there (start and device changes use the same `sync`). `StereoRouter.output` is the one in use.
