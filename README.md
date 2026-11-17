# MultiStereo

Kleine Menüleisten-App für macOS. Sie gibt die Stereosumme des Macs **gleichzeitig auf mehreren
Kanalpaaren** einer Soundkarte aus, zum Beispiel auf **1/2 und 3/4** eines Interfaces mit 4 Ausgängen.

Du brauchst dafür keinen virtuellen Audiotreiber (BlackHole, Loopback usw.). Die App nutzt die
*Core Audio Process Taps*, die es ab macOS 14.2 gibt.

## So funktioniert es

1. Ein globaler Stereo-Tap greift den Ton aller Apps ab. MultiStereo selbst ist davon ausgenommen.
2. Solange der Tap läuft, ist der Originalton der Apps stummgeschaltet. Dadurch hörst du nichts
   doppelt oder mit Verzögerung.
3. Ein privates Aggregate-Device aus Soundkarte und Tap schreibt L, R oder L+R auf jeden Ausgang,
   so wie du es eingestellt hast.

Es ist egal, welches Gerät in den Systemeinstellungen als Ausgabe eingestellt ist. Empfohlen ist
trotzdem die Soundkarte selbst, weil dann die Taps und die Ausgabe dieselbe Clock nutzen.

## Voraussetzungen

- macOS 14.2 (Sonoma) oder neuer
- Xcode oder die Command Line Tools (`xcode-select --install`)

## Bauen und starten

```bash
./build-app.sh
```

```bash
open build/MultiStereo.app
```

Wenn du möchtest, kopierst du die App danach nach `/Applications`. Das ist auch nötig, damit
„Bei Anmeldung starten“ zuverlässig funktioniert.

Beim ersten Start fragt macOS nach der Berechtigung **„Systemaudio aufnehmen“**. Erlaube sie.
Ohne diese Berechtigung kommt nur Stille an. Du kannst sie später ändern unter
*Systemeinstellungen → Datenschutz & Sicherheit → Bildschirm- & Systemaudioaufnahme*.

## Bedienung

Klicke in der Menüleiste auf das Lautsprecher-Symbol. Dort kannst du:

- MultiStereo mit dem Schalter ein- und ausschalten
- unter **Ausgabe** deine Soundkarte wählen
- für **jeden Ausgang** der Soundkarte festlegen, was dort ankommt: **Aus**, **L**, **R** oder
  **L+R** (Mono-Summe). Die Kanalnamen kommen vom Treiber, sonst steht dort „Ausgang N“.
- unter **Vorlagen** schnell umschalten: Stereo auf alle Paare (Standard), nur 1/2, Mono auf alle
  oder alle aus
- mit dem **Lautstärkeregler** die Ausgabe auf allen Paaren gemeinsam anpassen

Die App speichert deine Einstellungen, das Routing für jede Soundkarte getrennt. Wenn sie beim Beenden aktiv war, startet sie beim nächsten
Mal automatisch. Ziehst du die Soundkarte ab, stoppt die App. Steckst du sie wieder an, läuft sie
weiter.

## Hinweise

- Hat die Soundkarte auch Eingänge, nimmt die App an, dass die letzten beiden Eingangskanäle des
  Aggregates der Tap sind. So ordnet Core Audio sie an.
- Die Lautstärketasten des Macs regeln die Soundkarte nur, wenn sie auch das System-Ausgabegerät
  ist. Sonst nimmst du den Regler in der App.

## Lizenz

GPL-3.0, siehe [LICENSE](LICENSE).
