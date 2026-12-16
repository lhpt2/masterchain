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

### 3.2 Adaptiver Resampler (Rust)
- Verhältnis nahe 1,0 (±0,1 %), das sich laufend ändert.
- Regelung über den Füllstand des Rings: Zielfüllstand z. B. 2 Puffer. Ein PI-Regler stellt das
  Verhältnis nach (so machen es auch JACKs `zita-a2j`/`alsa_out`).
- Qualität: Ein kurzer polyphaser Windowed-Sinc (z. B. 16–32 Taps) reicht bei Verhältnissen nahe
  1 und ist billig. Alternative ist die Crate `rubato` (`SincFixedOut` mit Ratio-Anpassung, ohne
  Allokation nach dem Anlegen).
- Läuft ein Interface mit **anderer Abtastrate** (Bluetooth oft 48 kHz, Engine 44,1 kHz), macht
  derselbe Resampler auch das feste Verhältnis.

### 3.3 Swift: `OutputStream` pro Interface (neu, `Audio/OutputStreams.swift`)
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

0. **Machbarkeit** (kleines Test-Target): Tap-Aggregat ohne Interface plus ein IOProc direkt auf
   einem Interface, Ring ohne Resampler. Zwei Interfaces, eines abziehen: Spielt das andere weiter?
1. **Rust**: Ring und adaptiver Resampler mit Tests (Drift ±200 ppm, Ratenwechsel 44,1↔48 kHz,
   Füllstand stabil, kein Knacken bei Unterlauf).
2. **Swift**: `OutputStreams`, Umbau von `startIO`/`createAggregate` hinter der Einstellung, nur
   Ausgänge.
3. **Geräte kommen und gehen**: `deviceListChanged` ohne Neustart, Fallback ohne Neustart.
4. **Interface-Eingänge** über denselben Weg.
5. **Latenz**: automatische Ausrichtung als Vorschlag für die Delay-Kompensation, Statusanzeige
   (Füllstand, Resampler-Verhältnis pro Interface).
6. **Erprobung**, dann Standard. Das alte Aggregat bleibt als Rückfall.

## 7. Was ausdrücklich nicht dazugehört

- Linux: PipeWire gleicht dort schon pro Gerät aus. Die Rust-Bausteine sind trotzdem nutzbar.
- Die Clock-Einstellungen bleiben, bestimmen aber nur noch den Engine-Takt (bzw. das Taktgerät).
