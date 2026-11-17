# MultiStereo

[![CI](https://github.com/lhpt2/mac-multistereo/actions/workflows/ci.yml/badge.svg)](https://github.com/lhpt2/mac-multistereo/actions/workflows/ci.yml)

**Die Stereosumme des Macs gleichzeitig auf mehreren Ausgängen einer Soundkarte ausgeben.**

MultiStereo ist eine kleine Menüleisten-App für macOS. Sie nimmt alles, was der Mac abspielt
(Musik, Browser, Videos, Systemklänge), und verteilt es frei auf die Ausgänge eines
Audio-Interfaces. Ein typischer Fall: Ein Interface mit 4 Ausgängen soll auf **1/2 und 3/4
dasselbe Stereosignal** ausgeben, z. B. für Abhöre und Kopfhörerverstärker oder für zwei
Lautsprecherpaare.

macOS selbst kann das nicht. Die *Multi-Output-Geräte* in der Audio-MIDI-Konfiguration
verteilen nur auf *verschiedene* Geräte, nicht auf mehrere Kanalpaare *desselben* Geräts.

> 🇬🇧 *A tiny macOS menu bar app that mirrors the system stereo mix onto any combination of
> output channels of an audio interface (e.g. outputs 1/2 and 3/4 at the same time). No virtual
> audio driver needed. It uses Core Audio process taps (macOS 14.2+).*

## Funktionen

- Für **jeden Ausgang** der Soundkarte legst du fest, was dort ankommt: **Aus**, **L**, **R** oder
  **L+R** (Mono-Summe)
- **Vorlagen**: Stereo auf alle Paare (1=L, 2=R, 3=L, 4=R …), nur 1/2, Mono auf alle, alle aus
- Kanalnamen kommen vom Treiber, wenn er welche liefert (z. B. „3: Line Out 3“)
- Gemeinsamer Lautstärkeregler, Änderungen wirken sofort ohne Aussetzer
- Das Routing wird **pro Soundkarte** gespeichert
- Ziehst du die Soundkarte ab, stoppt die App. Steckst du sie wieder an, läuft sie weiter
- Autostart bei der Anmeldung (optional)
- **Kein Treiber, keine Kernel-Extension, kein Neustart**. Die App ist eine normale App, die
  du wieder löschst wie jede andere

## Voraussetzungen

- macOS **14.2 (Sonoma)** oder neuer
- Zum Bauen: Xcode 15.2 oder neuer bzw. die Command Line Tools (`xcode-select --install`)

## Installation

Es gibt noch keine fertige Release-Version. Die App wird aus dem Quellcode gebaut:

```bash
git clone https://github.com/lhpt2/mac-multistereo.git
```
```bash
cd mac-multistereo
```
```bash
./build-app.sh
```
```bash
open build/MultiStereo.app
```

Wenn du möchtest, kopierst du die App nach `/Applications`. Das ist auch nötig, damit
„Bei Anmeldung starten“ zuverlässig funktioniert:

```bash
cp -R build/MultiStereo.app /Applications/
```

Beim ersten Start fragt macOS nach der Berechtigung **„Systemaudio aufnehmen“**. Erlaube sie.
Ohne diese Berechtigung kommt nur Stille an. Du kannst sie später ändern unter
*Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme*.

> Die App ist nur ad hoc signiert, nicht notarisiert. Lädst du eine fertig gebaute App von
> jemand anderem herunter, blockiert Gatekeeper sie zunächst. Öffne sie dann per Rechtsklick
> → *Öffnen*. Baust du sie selbst, tritt das Problem nicht auf.

## Bedienung

1. Klicke in der Menüleiste auf das Lautsprecher-Symbol.
2. Wähle unter **Ausgabe** deine Soundkarte.
3. Lege in der Liste **Ausgänge** für jeden Kanal die Quelle fest, oder nimm eine **Vorlage**.
4. Schalte MultiStereo mit dem Schalter oben rechts ein.

Am besten stellst du in den Systemeinstellungen dieselbe Soundkarte als Ausgabegerät ein.
Dann laufen der Systemton und MultiStereo mit derselben Clock, und die Lautstärketasten des
Macs regeln alle Kanäle. Nötig ist das aber nicht.

## So funktioniert es

```
 Apps ──► Core Audio ──► Process Tap (global, stereo) ──┐
                         Originalton stummgeschaltet    │
                                                        ▼
                         privates Aggregate-Device = Soundkarte + Tap
                                                        │  IOProc: Routing pro Kanal
                                                        ▼
                         Soundkarte: Out 1 = L, Out 2 = R, Out 3 = L, Out 4 = R, …
```

1. Ein **globaler Stereo-Tap** (`CATapDescription`, ab macOS 14.2) greift den Ton aller Apps
   ab. MultiStereo selbst ist davon ausgenommen.
2. Solange der Tap läuft, ist der **Originalton der Apps stummgeschaltet** (`mutedWhenTapped`).
   Dadurch hörst du auf 1/2 nichts doppelt oder mit Verzögerung.
3. Ein **privates Aggregate-Device** aus Soundkarte und Tap liefert den Tap als Eingang. Eine
   Echtzeit-Callback-Funktion schreibt L, R oder L+R auf jeden Ausgang, so wie du es eingestellt
   hast. Sie arbeitet ohne Speicherreservierung und ohne Locks.

Das Aggregate-Device ist privat und taucht deshalb nirgends in der Geräteliste auf. Beendest du
die App, entfernt macOS es automatisch.

### Latenz

Der Weg über den Tap kostet ungefähr einen zusätzlichen Audio-Buffer. Bei üblichen
Buffergrößen sind das wenige Millisekunden. Zum Musikhören, für Video und zum Abhören reicht
das problemlos. Spielst du live über eine DAW ein, routest du dort direkt auf die Ausgänge.

## Bekannte Einschränkungen

- Hat die Soundkarte auch Eingänge, nimmt die App an, dass die letzten beiden Eingangskanäle des
  Aggregates der Tap sind. So ordnet Core Audio sie an.
- Es wird immer die **gesamte** Systemsumme abgegriffen. Einzelne Apps lassen sich (noch)
  nicht getrennt routen.
- Ist eine andere Soundkarte als System-Ausgabe eingestellt, wirken die Lautstärketasten nicht
  auf MultiStereo. Nimm dann den Regler in der App.

## Entwicklung

```
Sources/
  MultiStereoCore/   plattformunabhängige Logik: Routing, Mixer, Vorlagen (getestet)
  MultiStereo/       macOS-App: Core-Audio-Anbindung (Tap, Aggregate, IOProc) und SwiftUI-Oberfläche
Tests/
  MultiStereoCoreTests/
Resources/Info.plist App-Metadaten inkl. NSAudioCaptureUsageDescription
build-app.sh         baut build/MultiStereo.app
```

Tests ausführen:

```bash
swift test
```

Die Tests decken den Echtzeit-Mixer ab, also die Duplizierung auf mehrere Paare, Mono-Summe,
Gain, stumme Kanäle, mehrere Ausgabebuffer und zu kurze Eingaben. Dazu kommen die Zuordnung der
Tap-Kanäle, die Vorlagen und das Speichern/Laden des Routings. Den Core-Audio-Teil (Tap,
Aggregate-Device) testest du am echten Gerät. Die GitHub-Actions-CI führt bei jedem Push
`swift test` aus und baut die App.

Beiträge, Fehlerberichte und Ideen sind willkommen, gern als Issue oder Pull Request.

## Lizenz

[GPL-3.0](LICENSE)
