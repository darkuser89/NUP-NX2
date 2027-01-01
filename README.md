# NUP Studio

Native SwiftUI-App für Apple-Silicon-Macs zum Arbeiten mit dem NUP-Containerformat von [a55uka/nup](https://github.com/a55uka/nup).

[![macOS Build und Release](https://github.com/darkuser89/NUP-NX2/actions/workflows/macos.yml/badge.svg)](https://github.com/darkuser89/NUP-NX2/actions/workflows/macos.yml)

Fertige, von GitHub Actions gebaute App: **[Releases herunterladen](https://github.com/darkuser89/NUP-NX2/releases/latest)**. ZIP entpacken und **NUP Studio.app** in Programme kopieren. Die App ist ad-hoc signiert, ohne Developer-ID-Signatur und Apple-Notarisierung.

Die durchsuchbare Offline-Hilfe öffnest du über **Hilfe → NUP Studio-Hilfe** oder **⌘?**. Das Fragezeichen in der Metadatenprüfung erklärt die Ergebnisse direkt. Das Handbuch gibt es auch als Datei auf [Deutsch](Help/de.md), [Englisch](Help/en.md) und [Rumänisch](Help/ro.md).

## Änderungen in v1.7.5 (Build 68)

- **NAS und SMB** – Meldet das NAS für eine unveränderte NUP nachträglich andere Zeitstempel oder Dateirechte, prüft NUP Studio die Datei erneut. Das vermeidet Fehlalarme beim Konvertieren, Kopieren, Umbenennen und Bearbeiten.
- **Entpacken und Reparieren** – Bei abweichenden Dateiattributen prüft die App vor der Freigabe die Identität und den Inhalt der Ausgabe. Das gilt auch für neu erstellte NUPs und Reparaturen mit einer zweiten NUP.
- **Bibliothek und Metadaten** – Die App prüft bei verspäteten SMB-Aktualisierungen auch die Stapelauswahl, Cover, NACP-Daten, Metadatenfreigaben und gespeicherte Prüfergebnisse erneut.
- **Originale schützen** – Geänderte Inhalte können auch bei gleicher Dateigröße erkannt werden. Beim Löschen von Originalen gelten weiterhin strenge Prüfungen. Bei großen NUPs kann das erneute Lesen etwas dauern.

## Änderungen in v1.7.4 (Build 67)

- **NAS und SMB** – Beim Rückgängigmachen einer Umbenennung erkennt NUP Studio den eigenen leeren Zielordner auch nach einer verzögerten Aktualisierung der Dateizeiten. Beim Speichern einer bearbeiteten Kopie prüft die App bei abweichenden Zeitstempeln die gesamte Kopie per SHA-256. Das kann bei großen Dateien etwas dauern.
- **Reparaturen** – Mehrdeutige Zuordnungen zwischen Basisspiel und DLC werden abgewiesen. Die Titel-ID aus dem Dateibaum muss aus der richtigen ExeFS-Datei stammen. Automatische Sortierkorrekturen erscheinen im Änderungsverlauf.
- **Schutz der Originale** – Ändert sich der Zielordner während der Stapelkonvertierung, bleibt das Original erhalten. Bei der Wiederherstellung bleiben fremde Dateien im Protokollordner unangetastet.
- **Entpacken und Bearbeiten** – Die App prüft vor der Freigabe, ob alle erwarteten Dateien und Ordner vollständig vorhanden sind. Nach der ersten hinzugefügten Datei lassen sich zuvor leere RomFS- und ExeFS-Bereiche einzeln entpacken.
- **Aufträge und Bibliothek** – Spät übersprungene Aufträge bleiben nicht mehr in der Warteschlange hängen. Ausfälle einer Netzwerkfreigabe blockieren unabhängige Aufträge seltener. Die Offline-Bibliothek verwirft veraltete Titel und Cover, wenn sie eine ersetzte Datei erkennt.

## Änderungen in v1.7.3

- Hauptfenster, Seitenleiste, Suchfelder, Pop-ups und Dialoge verwenden wieder die Standarddarstellung. NUP Studio blendet weder den Schreibtisch noch Coverfarben in den Fensterhintergrund ein.

## Änderungen in v1.7.2

- NUP Studio erkennt angehängte Inhaltsverzeichnisse, die Dateien aus einem vorhandenen DLC zusätzlich in das RomFS des Basisspiels einbinden. Der Vergleich prüft Paketidentitäten, Pfade und vollständige Dateieinträge einschließlich Speicherort, Kompression und SHA-256.
- Unter **Einstellungen → NUP-Dateien öffnen** korrigiert **Nur DLC-Verweise automatisch reparieren** diesen Fall beim Öffnen im Original. Andere Reparaturen erfordern eine Bestätigung. **Automatisch reparieren** umfasst die neue Korrektur ebenfalls. Bibliotheksscans und **Nur lesen** lassen die Datei unverändert.

## Änderungen in v1.7.1

- Auf SMB-Freigaben schließt NUP Studio den Schreibzugriff auf neue NUP-Kopien vor der Prüfung und der weiteren Bearbeitung. Das verhindert Fehlmeldungen beim Speichern und Zurückkopieren, wenn das NAS den Zeitstempel erst beim Schließen aktualisiert.
- Meldet SMB nach einem Ordnerscan zusätzliche Zugriffsrechte, prüft die automatische Strukturreparatur die Datei vor einem erneuten Versuch vollständig auf Änderungen an Kopfbereich, Inhaltsverzeichnis und Metadaten. Die App ändert keine Dateirechte.

## Änderungen in v1.7.0

- **Reparatur mit zweiter NUP** erscheint nach **Vollständig prüfen (⇧⌘R)** bei beschädigten Dateiinhalten. Auch aus dem Bibliotheksbericht kannst du die Prüfung starten.
- **Zweite NUP wählen …** vergleicht für jede defekte Datei Titel-ID, Paketart, interne Version, exakten Pfad, Größe und SHA-256. Die App liest und prüft die benötigten Ersatzdaten. Abweichende Kompression ist möglich.
- **Reparierte Kopie sichern …** erstellt eine neue NUP mit den Metadaten und Covern des Originals und prüft alle Dateiinhalte der Kopie. Beide Eingaben bleiben unverändert. Dafür brauchst du ein gültiges Inhaltsverzeichnis, passenden Ersatz für alle beschädigten Dateien und Platz für eine vollständige Kopie.

## Änderungen in v1.6.2

- **Aufträge und Verlauf** öffnest du über das Listensymbol unten rechts. Hier kannst du Konvertierungen umsortieren, einzelne Einträge pausieren oder überspringen und nur fehlgeschlagene Aufträge wiederholen. Nach einem NAS-Ausfall laufen unabhängige Aufträge weiter.
- Speichere einen Stapel mit **Für später speichern** und wähle **Start planen** in der Warteschlange. Die App muss geöffnet sein und wartet bei offenen Entwürfen. Der Zeitplan gilt einmalig. Beim geplanten Start bleiben die Originale erhalten.
- **Auftragsverlauf** zeigt Ergebnisse, Dauer und bei Datenübertragungen den durchschnittlichen Durchsatz. **Änderungsverlauf** zeigt pro Pfad Bearbeitungen, Reparaturen und erfolgreiche Vollprüfungen. Zuletzt gesicherte Metadaten samt Cover lassen sich nach Rückfrage und erneuter Dateiprüfung wiederherstellen.
- Lokal bleiben bis zu 1.000 Ereignisse mit Dateipfaden und bis zu 128 MiB für frühere Metadaten gespeichert. Unter **Verlauf löschen …** entfernst du beide Verläufe. Offene Aufträge und NUP-Dateien bleiben erhalten.

## Änderungen in v1.6.1

- Die **Bibliotheksübersicht** zeigt Speicher, Prüfstatus, Korrekturmöglichkeiten und Bibliotheksordner. Ein Klick filtert die passenden NUPs.
- **Bibliotheken abgleichen …** vergleicht zwei getrennte Ordner anhand der geladenen Titel-IDs, Versionen und DLCs. Nach Bestätigung werden fehlende Titel mit freiem Dateinamen direkt in den Zielordner kopiert. Die App prüft den Platzbedarf, liest jede Kopie per SHA-256 zurück und prüft ihre Inhalte. Vorhandene Dateien bleiben erhalten.
- **Zuletzt hinzugefügt** verwendet das erste Erfassungsdatum eines Pfads im lokalen Cache. Beim Aktualisieren bleiben unveränderte Einträge erhalten.
- **Auswahl entpacken …** exportiert einzelne Dateien und ganze Ordner aus dem gewählten Paket. Beim Entpacken aller Varianten hält die App nur den aktuellen Pfad und die Position im Dateibaum für den nächsten Schritt bereit.

## Änderungen in v1.5.16

- **⌘F** kombiniert Suchbegriffe aus Spielname, relativem Pfad, Publisher, Version und Titel-ID. Die Suche nutzt auch lokal gespeicherte Metadaten.
- Das Pfeilsymbol neben dem Filter sortiert Liste und Coveransicht. In der Liste stehen unter **Spalten** zusätzlich Version, DLC-Anzahl, Publisher, Titel-ID und Änderungsdatum zur Wahl.
- **Filter → Zustand** und die anklickbaren Zahlen in der Bibliotheksstatistik helfen beim Finden fehlender Cover, fehlender Versionsangaben und ausstehender Prüfungen. Der lokale Prüfverlauf unterscheidet bestätigte Dateifehler von Lesefehlern und Offline-Einträgen.
- Beim Lesen von LZ4B bündelt NUP Studio benachbarte Blöcke in Abschnitte von bis zu 1 MiB entpackter Daten. Jeder Block behält seine eigene Größenprüfung. Die SHA-256-Prüfung gilt weiter für jede vollständige Datei.

## Änderungen in v1.5.15

- Beim Packen, Konvertieren und Prüfen gibt die App temporäre Daten nach jedem Block frei.
- Die Bibliothek zeigt gespeicherte Einträge sofort als offline und aktualisiert die Ordner unabhängig voneinander. Im Ordnermenü schaltet **Nur manuell** automatische Abgleiche für den Ordner einschließlich verschachtelter Bibliotheken aus. Die Statistik bleibt beim Nachladen geöffnet und aktualisiert sich.
- **Entpacken**, **Speichern unter …** und Exporte prüfen das Ziel vor dem Schreiben, einschließlich der Kapazität, falls verfügbar. Auf SMB kann die App Zielnamen kurz reservieren. Die beteiligten Namen währenddessen auf allen Geräten unverändert lassen.
- **Vor Reparaturen nachfragen** ist die neue Voreinstellung. **Nur lesen** sperrt die Bearbeitung beim Öffnen. Separate Bibliotheksaktionen bleiben verfügbar.
- **Bereinigung ausstehend …** ermöglicht einen erneuten, bestätigten Versuch einschließlich manuell aktualisierter Ordner.

## Neu in v1.5.13

- Im Modus **Automatisch reparieren** korrigiert NUP Studio beim Öffnen eindeutig nachgewiesene doppelte leere DLC-Verzeichnisse in nachträglich angehängten Inhaltsverzeichnissen. Dabei wird die Originaldatei geändert. Für eine rein lesende Prüfung wähle **Diagnose / Reparatur**.
- Klicke in der Bibliothek auf das gelbe Warnsymbol, um fehlende Metadaten zu sehen, sie zu bearbeiten oder direkt aus der NUP zu ergänzen.
- Automatische Spielcover für Finder-Symbole sind vorübergehend deaktiviert. Die Quick-Look-Vorschau per Leertaste bleibt verfügbar.

## Automatische GitHub-Builds und Releases

GitHub Actions führt bei Pushes nach `main`, Pull Requests und Versions-Tags die Tests aus und baut danach die Release-App auf einem ARM64-Mac-Runner. ZIP und SHA-256-Datei sind anschließend sieben Tage als Workflow-Artefakt verfügbar. Nur erfolgreiche Versions-Tag-Builds veröffentlichen zusätzlich ein dauerhaftes GitHub-Release. Der Release-Job lädt ausschließlich das im selben Workflow gebaute Artefakt und prüft dessen SHA-256; lokale Apps werden nicht hochgeladen. Für die Automation reicht GitHubs eingebautes `GITHUB_TOKEN`, ohne eigene Zugangsdaten im Repository.

Neue Version veröffentlichen:

```sh
git push origin main
git tag v1.0.1
git push origin v1.0.1
```

Das Versions-Tag hat das Format `vMAJOR.MINOR.PATCH` und bestimmt die Versionsnummer der veröffentlichten App. Alle GitHub-Builds übernehmen die Buildnummer aus `CURRENT_PROJECT_VERSION` des Xcode-App-Targets `NUPStudio`. Vor dem Verpacken prüft der Workflow, ob `CFBundleVersion` in der fertigen App mit diesem Wert übereinstimmt.

Ein bereits veröffentlichtes Release bleibt unverändert. Unter **Actions → macOS Build und Release → Run workflow** lässt sich zusätzlich ein Build ohne Veröffentlichung starten. `script/ci_build.sh` ist ausschließlich für GitHub Actions vorgesehen.

## Öffnen und starten

### Geöffnete NUP prüfen und Befunde auswählen

**Prüfen** bzw. **⇧⌘R** prüft die gespeicherte NUP vollständig und zeigt eine Befundliste. Die Prüfung streamt die Inhalte lokal, sammelt Datei-/Hash-/Dekompressionsfehler und läuft nach einem einzelnen Dateifehler weiter. Paket und vollständiger interner Pfad stehen beim Befund. Bei mehr als 10.000 Dateifehlern werden alle Dateien geprüft, aber nur die ersten 10.000 Details angezeigt. Strukturfehler, die keinen sicheren Dateibaum zulassen, werden gesondert gemeldet; dann gibt es keine Zusage einer vollständigen Inhaltsprüfung.

Dateifehler auswählen und **In Dateiliste auswählen** markieren die betroffenen Dateien eines Pakets. Es wird nichts gelöscht. **Prüfergebnis** öffnet den letzten Bericht ohne erneutes Lesen der Spieldaten; **Alle Dateien zeigen** kehrt zur normalen Inhaltsliste zurück. Sichere Paket-/RomFS-/UUID-Korrekturen lassen sich per Auswahlkästchen und **Auswahl reparieren** gezielt anwenden. Notwendige Abhängigkeiten werden vor dem Schreiben geprüft. Prüfsummen und UUID werden passend zur Auswahl aktualisiert. Beschädigte Dateiinhalte werden nicht erfunden oder durch neue Hashes als intakt ausgegeben.

Die Prüfung erhält offene Entwürfe und verändert die NUP nicht. Vor einer Reparatur muss der Entwurf übernommen oder verworfen und erneut geprüft werden. Ein zwischenzeitlich geänderter Dateistand macht die Schreibvorschau ungültig.

Verweisen mehrere Dateien auf denselben Datenblock mit identischer Größe, Kompression und Prüfsumme, liest die vollständige Prüfung den Block nach erfolgreicher Kontrolle nur einmal. Bei einem Fehler prüft sie jeden betroffenen Pfad einzeln. Der Fortschritt berücksichtigt auch große Einzeldateien.

Bei schreibgeschützten Dateien zeigt NUP Studio einen Hinweis im Container und in der Reparaturvorschau. Prüfe im Finder mit **⌘I** den Schreibschutz und die Zugriffsrechte der Datei und ihres Ordners. Öffne die NUP nach einer Rechteänderung erneut. NUP Studio ändert keine Dateirechte automatisch.

1. `NUPStudio.xcodeproj` in Xcode öffnen.
2. Scheme **NUPStudio**, Ziel **My Mac** auswählen.
3. Mit **⌘R** bauen und starten.

Benötigt macOS 14 oder neuer, einen Apple-Silicon-Mac und Xcode 15 oder neuer. Das Projekt ist auf `arm64` eingestellt und verwendet für lokale Builds Ad-hoc-Signierung ohne Entwicklerteam. Für die Weitergabe außerhalb des eigenen Macs eigene Signierung und Notarisierung einrichten.

Der komplette Quellcode einschließlich Zstandard ist enthalten. Kein Python, Homebrew oder Paketdownload zum Bauen oder Ausführen erforderlich. XcodeGen ist nur nötig, wenn `project.yml` geändert und das Projekt neu generiert werden soll. Das fertige Xcode-Projekt ist bereits enthalten.

Alternativ:

```sh
./script/build_and_run.sh
./script/build_and_run.sh --verify
./script/build_and_run.sh --debug
./script/build_and_run.sh --logs
./script/build_and_run.sh --build-only
```

Das Skript verwendet genau einen stabilen Buildbaum unter `../../builds/NUPStudio`, außerhalb der Projektquellen. Mit `NUP_BUILD_DIR=/absoluter/externer/Pfad` lässt sich diese Ablage ändern. Keine Buildablage innerhalb von Code- oder Auditordnern wählen. Der Codex-Run-Button verwendet dasselbe Skript.

## Bedienung

Unter **NUP Studio → Einstellungen** (`⌘,`) wählst du **Systemsprache**, **Deutsch**, **Română** oder **English**. Automatisch verwendet die App die erste bevorzugte macOS-Sprache, bei anderen Sprachen Englisch. Die Auswahl wirkt sofort und wird für den nächsten Start gespeichert.

- **Container**: NUP öffnen oder in das Fenster ziehen; Paket auswählen, Dateibaum durchsuchen und Metadaten bearbeiten.
- **Bibliothek**: **NUP-Ordner** auswählen (⇧⌘O). Alle regulären `.nup`-/`.NUP`-Dateien einschließlich Unterordnern erscheinen mit Pfad und Größe. Über der Sammlung lässt sich zwischen **Liste** und **Coveransicht** wechseln. Die App merkt sich die Ansicht. Nach Spielname, Dateiname, Pfad, Titel-ID, Publisher oder Version filtern, einen Eintrag auswählen und **Öffnen** anklicken oder den Eintrag doppelklicken. In der Liste steht der Pfad unter dem Spielnamen. **Neu einlesen** aktualisiert die Liste; **Zur Bibliothek** führt vom geöffneten Container zurück. Symbolische Links werden übersprungen. Gespeicherte Ordner werden beim nächsten Start unabhängig aktualisiert, sofern **Nur manuell** ausgeschaltet ist. Ist das Laufwerk getrennt, bleibt die Auswahl erhalten; nach dem Verbinden **Erneut versuchen** wählen. Die Ordnersuche liest zuerst nur Namen und Dateiattribute. Anschließend werden Spielnamen und Cover im Hintergrund aus den NUP-Metadaten nachgeladen. Die Spieldaten werden dafür nicht gelesen oder entpackt. Ordner, die außerhalb von **Erstellen** ins Fenster gezogen werden, öffnen ebenfalls die Bibliothek.
- Beim Zurückwechseln zur **Bibliothek** bleiben Scrollposition, Auswahl, Suche und Filter in derselben Bibliothek erhalten.
- Der **Bibliothekscache** speichert Metadaten und kleine Cover auf dem Mac über Neustarts hinweg. Die Datenbank nutzt bis zu 64 MiB. Unter **Einstellungen → Bibliothekscache** kannst du den Cache abschalten und leeren. Die App prüft beim Einlesen weiterhin, welche Dateien sich geändert haben.
- Mit **Umbenennen …** erhältst du für die ausgewählten NUPs eine Vorschau. Die Standardvorlage ist `{title} [{id}] [{version}]-{codec}`. Unter **Einstellungen → Namensvorlage** kannst du sie anpassen und auch `{dlc}` für die Anzahl der DLCs verwenden. Erst die Bestätigung ändert Dateinamen. Beim Erstellen bleibt der Vorschlag im Speicherdialog editierbar.
- Markiere eine NUP im **Finder** und drücke die **Leertaste** für Cover, Titel, Publisher, Version, Titel-ID, Pakete, Updates, DLCs, Kompression und Größe. Quick Look liest dafür bis zu 5 MiB. Bei zu großen Dateitabellen bleibt die Kompression offen. Die automatischen Spielcover im Finder sind vorübergehend deaktiviert und unter **Einstellungen → Darstellung** als „In Arbeit“ gekennzeichnet.
- **Metadaten prüfen** prüft die ausgewählten NUPs nacheinander und zeigt pro Datei die möglichen Änderungen. Wähle die NUPs und Felder für **Nur Fehlendes ergänzen** aus. Bestehende Texte und Cover bleiben erhalten. **Vollständig reparieren** kann nach Bestätigung auch Feldzuordnungen korrigieren und eigene Cover ersetzen. Die App überspringt Dateien, die sich seit der Vorschau geändert haben oder zuerst eine Containerreparatur benötigen. Bei Abbruch bleiben bereits abgeschlossene Reparaturen erhalten.
- **Prüfen**: vollständige SHA-256-Prüfung aller Dateien. Das Aktionsmenü bietet zusätzlich eine reine Strukturprüfung.
- **Diagnose / Reparatur**: Über die Werkzeugleiste, **Container → NUP diagnostizieren / reparieren …** (⇧⌘D) oder das Kontextmenü einer Bibliothekszeile aufrufen. Scheitert das Öffnen, erscheint die Diagnose automatisch. Die Vorschau zeigt alte und vorgeschlagene Titel-IDs, Paketarten, interne NCM-Versionen und Standalone-Flags samt Belegdateien. Für eindeutig wiederherstellbare leere RomFS-Einträge zeigt sie außerdem **/romfs wieder verbinden**, die korrigierte Eintragszahl und vorhandene Namen. Mit **Auswahl reparieren** speicherst du die markierten Korrekturen. Bei einer separaten UUID- oder Strukturreparatur heißt die Schaltfläche **UUID reparieren** oder **Containeraufbau reparieren**.
- **Gesamte NUP entpacken** in der Werkzeugleiste oder mit ⇧⌘E schreibt alle Pakete in einen neuen Dump-Ordner. Basis, Updates und DLC liegen getrennt unter `base/`, `updates/<Version>/` und `dlc/<Titel-ID>/<Index>/`. Ein Update kann die meisten Spieldaten enthalten, auch wenn der RomFS-Ordner der Basis leer ist. Die App prüft jede Datei per SHA-256 und gibt den Zielordner erst nach erfolgreicher Prüfung frei.
- **Nur ausgewähltes Paket entpacken** im Aktionsmenü speichert das gewählte Paket ohne die anderen Pakete. Dort kannst du auch nur ExeFS oder RomFS entpacken. Die Paketauswahl zeigt die entpackte Größe pro Paket.
- **Konvertieren**: Eine geöffnete NUP über die Werkzeugleiste oder **Container → Kompression konvertieren …** als neue NUP mit **RAW (unkomprimiert)**, **Zstandard** (Stufe 1–19) oder **LZ4B** speichern. RAW dekomprimiert sämtliche Inhalte innerhalb der neuen NUP und kann erheblich mehr Platz beanspruchen. Damit lassen sich auch bisher vollständig unkomprimierte RAW-Container verkleinern. ExeFS-Programmdateien bleiben RAW; andere Dateien werden nur komprimiert gespeichert, wenn das kleiner ist. Das Ergebnis kann daher **Gemischt: RAW + Zstandard** oder **Gemischt: RAW + LZ4B** anzeigen. Bereits komprimierte NUPs lassen sich ebenfalls umwandeln. Alle Pakete, Verzeichnisse, logischen Dateihashes und Metadaten einschließlich unbekannter Felder bleiben erhalten. Die Originaldatei wird nicht verändert und vorhandene Zieldateien werden nicht überschrieben. Vorher vorgemerkte Änderungen müssen übernommen oder verworfen werden. Die App verarbeitet die Inhalte schrittweise ohne vollständig entpackten Spielordner und prüft sowohl die gelesenen Quelldaten als auch alle fertigen Dateiinhalte per SHA-256. Erst nach erfolgreicher Prüfung wird die neue NUP freigegeben. Bei Abbruch/Fehler wird die temporäre Ausgabe entfernt. Für die neue NUP ist zusätzlicher freier Speicherplatz nötig; eine Platzersparnis hängt von den Inhalten ab und wird nach Abschluss angezeigt.
- **Konvertieren auf SMB-Freigaben** funktioniert auch ohne exklusives Umbenennen und Hardlinks. Auf Netzlaufwerken reserviert NUP Studio den neuen Dateinamen direkt. Die Datei ist während der Konvertierung bereits sichtbar. Erst wenn die Inhaltsprüfung erfolgreich ist, schreibt die App den gültigen NUP-Header. Anschließend öffnet sie die Datei erneut und prüft den Stand auf dem Server. Bei einem regulären Abbruch entfernt sie die eigene unfertige Ausgabe. Nach einem Verbindungsabbruch kann eine unvollständige Datei zurückbleiben.
- **Automatische Bereinigung** beim Start, beim Einbinden eines Laufwerks und nach dem Ruhezustand entfernt abgebrochene Ausgaben vom Packen und Konvertieren. Die App prüft nur die lokal in „Application Support“ vorgemerkten Pfade und überspringt bei automatischen Versuchen manuelle Ordner. Die App prüft, ob der Schreibvorgang beendet ist und die Kennung im Dateikopf zum Eintrag passt. Bei versteckten lokalen Arbeitsdateien mit fertigem Dateikopf vergleicht sie nach einem Absturz zusätzlich den vorgemerkten Namen, die Identität der Datei, die Größe und den Dateikopf. So kann sie auch eine eigene `.partial`-Datei zwischen Prüfung und Umbenennung entfernen. Ein nicht erreichbares Ziel wird später erneut geprüft. Die Anzahl entfernter Dateien steht im Sitzungsprotokoll. Originale, fertige NUPs, ältere Dateien ohne Eintrag und Wiederherstellungsprotokolle bleiben erhalten.
- **Mehrere NUPs konvertieren** geht in der Bibliothek über die Liste oder die Coveransicht. Mit **⌘-Klick** wählst du einzelne Dateien aus, mit **⇧-Klick** einen Bereich. Die Auswahl erscheint rot. Wähle **Konvertieren …**, die Kompression und den Speicherort. Bei Einzel- und Stapelkonvertierungen ersetzt die App bisherige Kompressionskürzel am Namensende durch `-RAW`, `-ZSTD` oder `-LZ4B`. So wird bei der Konvertierung von `Spiel-RAW.nup` zu Zstandard der Name `Spiel-ZSTD.nup` vorgeschlagen. Auch alte Ketten wie `Spiel-RAW-ZSTD.nup` werden beim nächsten Namensvorschlag bereinigt. Mit **Einzeln festlegen** wählst du für jede Datei einen eigenen Pfad. Alle Ziele stehen vor dem Start fest. Die App arbeitet in der angezeigten Reihenfolge, überspringt belegte Ziele und zeigt am Ende die Ergebnisse pro Datei.
- **RAW (unkomprimiert)** als Ziel in der Bibliothek überspringt NUPs, die bereits vollständig unkomprimiert sind. Sie bleiben in der Liste sichtbar und benötigen keinen Zielpfad. Auch bei aktivierter Löschoption bleiben sie erhalten. NUPs mit RAW + Zstandard oder RAW + LZ4B werden vollständig in RAW konvertiert. Die App erkennt die Kompression am Inhalt der NUP, unabhängig vom Dateinamen.
- **Originale nach erfolgreicher Prüfung endgültig löschen** ist bei jedem neuen Stapel ausgeschaltet. Wenn du die Option aktivierst und einmal für den Stapel bestätigst, entfernt die App jedes Original direkt nach Prüfung und erfolgreichem Speichern seiner Ausgabe **ohne Papierkorb**. Auf Netzlaufwerken prüft die App vor dem Löschen alle Inhalte der fertigen Zieldatei erneut unter einer Dateisperre. Das kostet zusätzliche Lesezeit. Wenn das Laufwerk die Synchronisierung des Zielordners ablehnt, bleibt das Original erhalten. Auch bei gleicher oder größerer Ausgabedatei gilt diese Auswahl. Bei einem Fehler bleibt das betroffene Original erhalten. Ein Abbruch stoppt die laufende Konvertierung und die Warteschlange. Bereits abgeschlossene Löschungen lassen sich damit nicht rückgängig machen.
- Bei geöffneten NUPs mit Zstandard-Anteil kannst du neben der Kompressionsanzeige **Stufe ermitteln** wählen. Nur auf Klick vergleicht die App bis zu vier verschiedene Datenbereiche aus Dateien bis 4 MiB mit den Stufen 1 bis 19. Sie prüft die Stichproben per SHA-256 und vergleicht die neu komprimierten Bytes im Arbeitsspeicher. Die NUP bleibt unverändert. **Stufe ≈ 10** bedeutet, dass nur Stufe 10 zu den Stichproben passt. Die Statusleiste und der Hinweistext zeigen alle passenden Stufen. Unterschiedliche Einstellungen, Encoder-Versionen oder gemischte Stufen können eine eindeutige Zuordnung verhindern.
- Unter **Erstellen → Kompression** kannst du einen Dump-Ordner direkt mit **RAW** (unkomprimiert), **Zstandard** (Stufe 1–19, standardmäßig 3) oder **LZ4B** packen. Wähle die Quelle, ergänze bei Bedarf Metadaten und speichere die NUP außerhalb des Quellordners. Bei LZ4B bleiben ExeFS-Programmdateien unkomprimiert. Wenn sich eine Datei durch Kompression nicht verkleinert, speichert die App sie als RAW. Eine separate Konvertierung ist nicht erforderlich.
- **Cover in der Bibliothek vormerken**: Auf Cover/Platzhalter oder **Cover …** klicken, Paket und PNG/JPEG wählen, **Cover vormerken**. Das Cover landet im gemeinsamen Entwurf. Erst **Übernehmen** speichert es zusammen mit anderen Änderungen. Der Spielname und die Bibliothekszeile werden nach erfolgreichem Speichern aktualisiert.
- **Metadaten**: Titel, Publisher, angezeigte Version, Cover, Sprachtitel/-Cover, Quelle und Build-ID bearbeiten. **Cover kopieren** übernimmt das aktuelle Cover eines anderen Pakets oder gibt es an ausgewählte Pakete im selben Container weiter. **Aus Quelle lesen** ergänzt leere Felder und fehlende Sprachtitel aus eingebetteten NACP-Metadaten, einer `control.nacp` im Paket oder einer separat ausgewählten `.nacp`-Datei. Bei **Aus diesem Paket lesen** haben die Original-Icons des Spiels Vorrang vor abweichenden Covern. Beim Import einer externen NACP-Datei werden nur fehlende Cover ergänzt. Titel und Publisher lassen sich auch aus einem anderen Paket ergänzen. **Übernehmen** speichert den gemeinsamen Entwurf. Titel-ID, Paketart und interne Version bleiben geschützt. Unveränderte und unbekannte Metadaten werden bytegenau erhalten, auch wenn einzelne vorhandene Sprach-/Bildfelder nicht lesbar sind.
- Unter **Metadaten → Sprachen → 14 Sprachen ergänzen** füllst du fehlende Titel und Cover im ausgewählten Paket mit dessen aktuellem Spieltitel und Cover. Vorhandene Übersetzungen, Sprach-Cover und weitere Sprachen bleiben erhalten. Die Kürzel sind `en-us`, `en-gb`, `ja`, `fr`, `de`, `es-419`, `es`, `it`, `nl`, `fr-ca`, `ru`, `ko`, `zh-hant` und `zh-hans`. Die Funktion ergänzt nur die Anzeige in den Metadaten. Sie übersetzt keine Texte und ändert keine Spielsprachen. Prüfe den Entwurf und speichere ihn mit **Übernehmen**.
- **Dateien hinzufügen/entfernen**: Unter **Inhalte** Paket/Zielordner wählen und Dateien hinzufügen oder zum Entfernen vormerken. Neue Dateien erscheinen mit Plus-Markierung, geplante Entfernungen durchgestrichen. **Entfernen zurücknehmen** hebt die Vormerkung auf; das Entfernen einer vorgemerkten neuen Datei nimmt nur sie aus dem Entwurf. Dateien mit gleichem Namen können ersetzt werden, indem die alte Datei zum Entfernen und die neue zum Hinzufügen vorgemerkt wird. Die Auswahl der Quelle wird bei Übernehmen erneut auf Veränderungen geprüft.
- **Gemeinsam speichern**: Die Entwurfsleiste erscheint bei Änderungen und gilt für alle Pakete der geöffneten NUP. **Speichern unter …** steht auch ohne Änderungen im Menü **…** des Containers bereit. **Übernehmen** (⌘S) speichert Metadaten und Dateiänderungen gemeinsam direkt in der Originaldatei, mit Rücknahme bei Abbruch/Fehler. Bis dahin bleibt die NUP unverändert. **Verwerfen** setzt nur den Entwurf zurück. **Speichern unter …** (⇧⌘S) speichert den gesamten Entwurf in einer neuen NUP und kopiert dafür deren Spielinhalte; das Original bleibt erhalten. Beim Öffnen einer anderen Datei, Diagnose, Erstellen, Schließen oder Beenden fragt die App nach Übernehmen/Verwerfen/Abbrechen. Ein Entwurf bleibt bei einem Fehler erhalten; nach bestätigter Rücknahme kann er erneut übernommen werden. Nicht übernommene Entwürfe werden nicht über einen erzwungenen Prozessabbruch hinweg gespeichert.
- **Finder-Doppelklick**: NUP-Dateien werden über die native macOS-Dateiübergabe angenommen. Beim App-Start wird der Dateiwunsch bis zur Anbindung des Fensters gepuffert; bei laufenden Vorgängen wird er anschließend geöffnet. Ein geschlossenes Hauptfenster wird wieder angezeigt. Offene Entwürfe bleiben durch die bestehende Rückfrage geschützt.
- **⌘O** öffnen, **⌘N** erstellen, **⌘S** übernehmen, **⇧⌘S** speichern unter, **⇧⌘R** prüfen, **⇧⌘E** entpacken, **⌘.** abbrechen.

Unterstützte Quellstruktur:

```text
dump/
  base/exefs/…
  base/romfs/…
  updates/458752/exefs/…
  updates/458752/romfs/…
  dlc/040074a01bf13001/0/romfs/…
  dlc-updates/040074a01bf13001/7/romfs/…
  system/040074a01bf14000/8/romfs/…
```

Die Basis kann auch direkt unter `dump/exefs/` und `dump/romfs/` liegen. Daneben liegende Updates, DLCs, DLC-Updates und Systempakete werden jeweils separat gepackt. Mehrere Pakete mit derselben Versionsnummer erhalten beim Entpacken Ordner wie `7`, `7-2` und `7-3`. Die App erkennt diese Namen beim erneuten Packen.

Leere Basispakete werden übersprungen. Updates ohne Basis erhalten das Standalone-Flag. Die Option für `.listing` gilt auch für Pakete, die ausschließlich solche Dateien enthalten. Die App lässt `.DS_Store` immer aus und weist symbolische Links und Spezialdateien ab.

### Titel und Cover aus dem Dump

Beim Auswählen oder Ablegen eines Dump-Ordners unter **Erstellen** liest NUP Studio die `control.nacp` und passende Bilddateien wie `icon_AmericanEnglish.dat`, `icon_German.dat` und `icon_Japanese.dat`. Sie können direkt im Paketordner oder zusammen in `control/` oder `romfs/` liegen. Die App übernimmt Titel, Publisher, angezeigte Version und die vorhandenen Sprachvarianten. Für das Hauptcover bevorzugt sie das Bild zum ausgewählten Titel. Andere Spieldaten mit der Endung `.dat` bleiben normale Dateien im Paket.

Du kannst die Vorschläge vor dem Erstellen ändern oder entfernen. Jedes Update erhält seine eigenen Daten, sofern es welche enthält. Die ursprüngliche NACP bleibt als separater Metadateneintrag erhalten. Wählst du einen neuen Ordner aus, werden die spielspezifischen Felder neu geladen. Deine Kompressionseinstellungen bleiben erhalten.

## Metadaten nach Spezifikation v1

Metadatenblöcke dürfen auch im freien Bereich nach der TOC und vor `blob_offset` liegen: `meta_offset` ist ein absoluter Dateioffset. Der Leser prüft weiterhin Header-/TOC-Grenzen und sämtliche Überlappungen. Das gilt für Öffnen, Bibliothek, Diagnose und Bearbeitung. Solche Dateien müssen nicht umgepackt oder an ihren Headern verändert werden.

NUP Studio verwendet die einbasierten TLV-Kennungen aus `SPEC.md`. Beim Öffnen und unter **NUP prüfen und reparieren** erkennt die App auch ältere Dateien, bei denen die Kennungen bei 0 beginnen oder nur Version, Titel und Publisher bereits an den richtigen Stellen stehen.

Beim Öffnen prüft NUP Studio jedes Paket auf fehlende Anwendungsdaten. Eine passende `control.nacp` liefert Titel, Publisher, angezeigte Version und Sprachtitel. Vorhandene Texte bleiben erhalten. Auch ein fehlender NACP-Eintrag wird aus der geprüften Datei ergänzt. Die interne Version ändert sich dabei nicht.

Liegen in `control/` und `control/Acd_1/` verschiedene Editionen, zeigt die Reparaturvorschau den ausgewählten NACP-Pfad pro Paket an. Eine bereits eingebettete NACP hat Vorrang, wenn sie mit der Datei im Paket übereinstimmt. Beim Erstellen aus einem Dump oder bei fehlender NACP verwendet die App den Programmindex der Titel-ID. Ein zugehöriges Update übernimmt die Editionsauswahl des Basisspiels und liest seine eigene NACP und seine Icons aus dem passenden Ordner im Update. Bei unklarer Zuordnung bleiben die Metadaten unverändert.

Gültige Original-Icons des Spiels haben Vorrang vor dem bisherigen Hauptcover und den Covern derselben Sprache, auch bei gleicher oder kleinerer Auflösung. Die Vorschau zeigt die Maße des Hauptcovers sowie die Zahl der ergänzten Sprachtitel und aktualisierten Sprach-Cover. Fehlt für eine Sprache ein lesbares Original-Icon, bleibt ihr bisheriges Cover erhalten.

Bei einem eindeutigen Befund zeigt **Metadaten reparieren** die Zuordnung pro Paket an. Erst **Auswahl reparieren** speichert die ausgewählten Metadaten direkt in der NUP. Die App prüft die gespeicherten Werte und lädt den Editor neu. Die Spieldaten bleiben an ihrem Platz und werden nicht neu gepackt. Der Bibliotheksscan ändert keine Dateien.

| Kennung | Bedeutung |
| --- | --- |
| 1 | NPDM |
| 2 | NACP |
| 3 | Cover/Icon |
| 4 | Angezeigte Version |
| 5 | Spielname |
| 6 | Publisher |
| 7 | Build-ID |
| 8 | Quelle |
| 9 | Sprachtitel |
| 10 | Sprach-Cover |

Kennung 0 allein löst keine Reparatur aus. Der Eintrag muss mit der geprüften `exefs/main.npdm` im selben Paket übereinstimmen. Unter Kennung 1 erwartet die Reparatur lesbare NACP-Daten. Eine vorhandene `control.nacp` im Paket muss dazu passen. Widersprüchliche Zuordnungen sperren die Reparatur. Unbekannte Erweiterungsfelder bleiben bytegenau erhalten.

## Leistung beim Packen und Konvertieren

Unter **Einstellungen → Leistung** und direkt bei der Wahl von Zstandard gibt es vier Profile. **Eco** nutzt höchstens zwei Threads, **Ausgeglichen** bis zu acht und **Maximale Leistung** alle verfügbaren Kerne. Unter **Benutzerdefiniert** wählst du die Threads automatisch, einzeln oder alle und kannst das RAM-Budget vorgeben. Das Budget für die Zstandard-Threads ist eine Schätzung und beträgt höchstens ein Viertel des physischen RAM. Es begrenzt die Threadzahl, während der übrige Speicherbedarf der App davon unabhängig ist. Der macOS-Stromsparmodus begrenzt die Zahl standardmäßig auf zwei Threads. Diese Option kannst du in den Einstellungen ausschalten.

Die Einstellungen gelten ab dem nächsten Auftrag. Die App verarbeitet eine NUP nach der anderen. Zstandard kann ab 16 MiB pro eingebetteter Datei parallel arbeiten, bei Stufen 17 bis 19 ab 32 MiB. Kleine Dateien und die Stufenanalyse verwenden einen Thread. Bei einem NAS kann die Übertragung die Geschwindigkeit begrenzen.

Die **Größenvorschau** findest du beim Erstellen, beim Konvertieren und über das Diagrammsymbol an jeder Stapelzeile. Sie untersucht bis zu sechs große Dateien mit jeweils höchstens 1 MiB Stichprobendaten im Arbeitsspeicher. Für RAW nutzt sie die bekannten Größen. Verteilung der Inhalte, Metadaten, Ausrichtung und mehrfach vorhandene Dateien können das Ergebnis beeinflussen.

Die Fortschrittsanzeige zeigt **MB/s** und die geschätzte **Restzeit** für die aktuelle NUP sowie bei mehreren Dateien für den **Stapel**. Sie misst die verarbeitete unkomprimierte Datenmenge. Die tatsächliche Schreibgeschwindigkeit auf dem Ziel kann davon abweichen. Die Restzeit berücksichtigt auch die zusätzliche Prüfung beim direkten Schreiben auf ein NAS mit aktivierter Löschoption. Zu Beginn einer Phase und bei längeren Unterbrechungen erscheint vorübergehend ein Strich.

Vor jeder NUP prüft die App den freien Speicherplatz im Zielordner. Bei der RAW-Konvertierung berücksichtigt sie gemeinsam genutzte Datenblöcke. Beim Packen kalkuliert sie vorab ohne mögliche Einsparungen durch identische Dateien. Bei komprimierten Ausgaben steht die endgültige Größe erst nach dem Schreiben fest. Die App warnt bei knappem Platz und prüft dann auch während des Schreibens nach. Kann ein Laufwerk den freien Platz nicht melden, zeigt sie einen Hinweis. Eine mögliche spätere Löschung des Originals zählt vorab nicht als freier Platz.

**Automatischen Ruhezustand verhindern** ist unter **Einstellungen → Packen und Konvertieren** standardmäßig aktiviert. Der Schutz gilt bis zum Abschluss oder Abbruch des Auftrags, einschließlich der Prüfung. Der Bildschirm darf sich ausschalten. Ein bewusst ausgelöster Ruhezustand oder das Zuklappen des MacBooks kann den Auftrag unterbrechen.

### Pausieren und später weiterarbeiten

**Pause** hält das Packen oder Konvertieren an der nächsten Verarbeitungsgrenze an. **Fortsetzen** setzt denselben Auftrag fort. Ein bereits laufender Zugriff auf ein Netzlaufwerk kann das Anhalten verzögern.

In der Bibliothek kannst du über **Für später speichern** einen Stapel vorbereiten. Beim Start speichert die App automatisch die offenen Aufgaben mit Dateipfaden, Zielkompression und Stufe lokal. Nach jeder geprüften Ausgabe entfernt sie den erledigten Eintrag. Bei einem Abbruch bleiben offene und fehlgeschlagene Einträge erhalten. Nach einem Neustart öffnest du in der Bibliothek **Warteschlange fortsetzen …**, prüfst die angezeigte Quellbibliothek und die Ziele und startest den Stapel. Die gespeicherten Quellpfade gelten auch dann, wenn du inzwischen eine andere Bibliothek geöffnet hast. Fehlt die Ausgabe, beginnt die Konvertierung von vorn. Ist eine Ausgabe bereits geschrieben, aber die Abschlussprüfung unterbrochen worden, gleicht die App bei unverändertem Ziel und denselben Einstellungen die gespeicherte Kennung, Pakete und Inhaltsverzeichnisse ab. Anschließend prüft sie die Nutzdaten vollständig. Bei Abweichungen bleiben beide Dateien erhalten. Das Löschen von Originalen musst du erneut aktivieren und bestätigen. **Verwerfen** entfernt ausschließlich die Warteschlange.

Beim Packen prüft die App bei jeder Quelldatei, ob sie noch dem Stand der Planung entspricht. Kann sie einen Paketordner wegen eines Lesefehlers nicht prüfen, meldet sie den Fehler oder versucht den Zugriff erneut. Nach einer Unterbrechung verwendet sie den bereits erstellten Packplan weiter. Haben sich die Dateikennungen geändert, muss der Auftrag neu gestartet werden.

Bei erkannten Verbindungsfehlern wartet die App vor bis zu fünf weiteren Versuchen jeweils 3, 6, 12, 18 und 21 Sekunden. Das Laufwerk muss unter demselben Pfad wieder erreichbar sein. Die App speichert keine NAS-Zugangsdaten. Wenn sich die Dateikennung während eines Stapels ändert, bleibt das Original erhalten. Vorhandene Zieldateien werden nie überschrieben.

**Filter** kombiniert die Suche mit RAW, Zstandard oder LZ4B. RAW zeigt nur vollständig unkomprimierte NUPs, die beiden anderen Filter schließen gemischte Dateien mit dem jeweiligen Codec ein. **Nur doppelte Titel-IDs** zeigt die IDs in Liste und Coveransicht an. Die App vergleicht die Basis-Titel-ID der gesamten Bibliothek. Verschiedene Versionen und DLC-Zusammenstellungen können dieselbe ID haben.

## Dateiverarbeitung

Bibliothek und geöffneter Container zeigen die gespeicherte Kompression: **RAW (unkomprimiert)**, **Zstandard**, **LZ4B** oder eine als **Gemischt** gekennzeichnete Kombination. Die Coveransicht verwendet die Kürzel RAW, ZSTD und LZ4B. Bei mehreren Paketen zeigt die App zusätzlich die Kompression des ausgewählten Pakets. Bei gleicher Kompressionsart steht dort die Anzahl der Dateien je Verfahren. Die Anzeige liest ausschließlich die Codec-Kennungen aus der TOC; Dateinamen werden dafür nicht ausgewertet und keine Spieldaten entpackt. Leere Dateien zählen nicht als eigenes Kompressionsverfahren. Die Anzahl je Verfahren steht im Hilfetext der Anzeige. Ungespeicherte Dateiänderungen sind darin noch nicht enthalten.

Die Bibliothek zeigt Spielnamen und Cover aus den lokalen Metadaten. Die Liste zeigt unter dem Titel den relativen Pfad mit Dateinamen. In der Coveransicht erscheint der Pfad als Hilfetext. Eine serielle Hintergrund-Warteschlange liest über den bestehenden NUP-Leser Header, TOC und Metadaten; sie führt keine Journal-Wiederherstellung und keine Schreibzugriffe aus. Cover werden mit ImageIO auf höchstens 128 Pixel verkleinert. Der flüchtige NSCache verwendet 32 MiB Kostenlimit und 512 Einträge; sichtbare Zeilen halten ihre Vorschaubilder zusätzlich. Der Änderungsverlauf kann frühere Cover lokal sichern. Die App lädt keine Cover aus dem Internet. Fehlende oder beschädigte Metadaten behalten einen Dateinamen und Platzhalter. Alle Angaben verwenden fest Spezifikation v1. Titel aus Sprachdaten bevorzugen de/de-de, dann en/en-us; Basispakete haben Vorrang. Die Vorschau ist keine vollständige Integritätsprüfung der Spielinhalte.

Ordnersuche und Suchfilter laufen im Hintergrund. Der Dateibaum wird pro geöffnetem Container und Paket einmal aufgebaut und bei Ansichtsaktualisierungen wiederverwendet. Die TOC liest Ganzzahlen ohne temporäre Datenkopien; die gleichen Bereichs- und Integritätsprüfungen bleiben aktiv.

Die Oberfläche bleibt während der Verarbeitung bedienbar. Dateien werden blockweise verarbeitet; SHA-256 nutzt CryptoKit, Zstandard 1.5.7 wird aus den mitgelieferten C-Quellen statisch eingebunden. Identische Dateiinhalte teilen sich einen Datenbereich. Unwirksame Kompression fällt auf RAW zurück. NUP-Inhalte werden weder entschlüsselt noch ausgeführt.

Die App liest und schreibt **LZ4B (Codec 2)** nach der [NUP-Erweiterung in a55uka/nup#43](https://github.com/a55uka/nup/issues/43). Beim Erstellen und Konvertieren schreibt sie unabhängige 64-KiB-Blöcke. Beim Lesen unterstützt sie Blockgrößen von 4 bis 64 KiB und unkomprimierte Ersatzblöcke. Sie prüft Blockanzahl, Flags, Offsettabelle, Blockgrößen und SHA-256 und liest die Offsettabelle seitenweise. Metadatenänderungen erhalten die vorhandenen LZ4B-Inhalte. Beim Hinzufügen von Dateien zu einer bestehenden NUP verwendet die App weiterhin Zstandard/RAW. Gewöhnliche `.lz4`-Frames außerhalb eines NUP-Containers sind kein unterstütztes Eingabeformat.

Unter **Einstellungen → NUP-Dateien öffnen** lässt sich die Voreinstellung **Vor Reparaturen nachfragen** ändern. Im Modus **Automatisch reparieren** korrigiert die App beim Öffnen eine abweichende Paket-UUID automatisch in der Originaldatei. Dasselbe gilt für Verzeichnisse, in denen zuerst alle Ordner und dann alle Dateien stehen, sofern beide Gruppen für sich nach UTF-8 sortiert sind.

Anschließend vergleicht die App bei Basis und Updates die **Titel-ID** mit der Programm-ID aus der jeweiligen `exefs/main.npdm`. Bei einer Abweichung aktualisiert sie die ID in der Pakettabelle, die TOC-Prüfsumme und die UUID. Das gilt auch für eine beim Erstellen manuell eingetragene ID. Ein temporäres Rücknahmeprotokoll schützt die Änderung. Dateiname, DLCs, Paketarten, Versionen, Metadaten und Spieldaten bleiben unverändert.

Pakete ohne eigene `exefs/main.npdm` behalten ihre ID. Schlägt die Prüfung einer Programmdatei fehl oder widersprechen ihr die eingebettete NPDM oder die zugehörigen CNMT-Daten, bleiben alle Titel-IDs unverändert. Die Statusleiste zeigt den Grund an.

Für eine rein lesende Prüfung **Diagnose / Reparatur** aufrufen. Auch das Durchsuchen der Bibliothek verändert keine NUP. Ohne Schreibzugriff lässt sich ein ansonsten gültiger Container lesen, prüfen und entpacken. Eine fehlerhafte TOC-Prüfsumme, doppelte Namen oder beliebig vertauschte Einträge werden nicht automatisch korrigiert.

Bei **nachträglich hinzugefügten Paketen** kann vor den Spieldaten noch das alte Inhaltsverzeichnis stehen, während der Header auf eine größere Tabelle am Dateiende verweist. Beim Öffnen erkennt NUP Studio diese Variante anhand der Dateigröße, der Grenzen beider Tabellen, der Basis-ID und der Prüfsumme des aktiven Inhaltsverzeichnisses. Die App repariert die Originaldatei nach Bestätigung oder im Modus **Automatisch reparieren**. Sie prüft auch die zusätzlichen Elternverweise leerer DLC-Verzeichnisse und entfernt sie nur bei eindeutiger Zuordnung. Sie setzt die aktive Tabelle nach vorn, verschiebt nur die dafür nötigen Datenblöcke und aktualisiert die UUID. Ein temporäres Protokoll ermöglicht die Wiederherstellung nach einem Abbruch. Beim Durchsuchen der Bibliothek bleibt die Datei unverändert.

Eine weitere unterstützte Nur-Lesen-Variante legt die TOC am Dateiende ab, setzt den Blob-Offset auf das Dateiende und kann im Header die frühere unkomprimierte Containergröße behalten. Der Leser akzeptiert diese Variante nur mit vollständiger TOC bis zum tatsächlichen Dateiende, gültigem TOC-Hash und vollständig davor liegenden, überschneidungsfreien Datei-/Metadatenbereichen. Prüfen und Entpacken verwenden dieselben Größen- und SHA-256-Kontrollen. **Containeraufbau reparieren …** zeigt eine Vorschau mit zu verschiebenden Daten, zusätzlichem Platzbedarf und temporärem Rücknahmeprotokoll. Die bestätigte Reparatur setzt die TOC an den Dateianfang und korrigiert Größe, Blob-Bereich und Datenverweise. Nur überdeckte Daten-/Metadatenblöcke werden bytegleich ans Dateiende kopiert und zurückgeprüft; andere Datenblöcke behalten ihre Offsets. Nach erfolgreicher strenger Strukturprüfung ist die Datei wieder bearbeitbar. Die frühere TOC kann als unreferenzierter Bereich in der Datei bleiben. Ein begrenztes, gestreamtes Rücknahmeprotokoll sichert den überschriebenen Anfang sowie alte und neue TOC. Abbruch oder Wiederherstellung stellt den vorherigen Aufbau samt ursprünglicher Dateigröße wieder her.

Beim Packen, Entpacken und bei **Speichern unter …** werden vorhandene Ausgabedateien und Zielordner nicht ersetzt. Diese Vorgänge verwenden temporäre Ausgaben neben dem Ziel und veröffentlichen sie nach erfolgreichem Abschluss.

**Änderungen übernehmen** bzw. **⌘S** liest und schreibt ausschließlich Verwaltungs- und Metadaten. Die Spielinhalte werden dabei weder kopiert noch dekomprimiert. Geschrieben werden der geänderte Metadatenblock, sein 64-Byte-Paketdatensatz und der 128-Byte-Header mit aktualisierter TOC-Prüfsumme und Dateigröße. Ein aktiver Metadatenblock am Dateiende wird wiederverwendet und kann wachsen oder schrumpfen. Liegt der Block innerhalb der Datei, wird die neue Fassung ans Ende angehängt; der frühere innere Block bleibt unreferenziert erhalten. Die Spielinhalte behalten ihre Offsets. Unveränderte Metadaten lösen keinen Schreibvorgang aus.

Vor dem ersten Schreibzugriff wird neben der NUP ein prüfsummengeschütztes Wiederherstellungsprotokoll angelegt. Es enthält nur die betroffenen Verwaltungsdaten sowie alte und neue Metadaten, maximal etwa 128 MiB; bei kleinen Textänderungen ist es typischerweise wenige KiB groß. Es wird nach erfolgreicher Strukturprüfung entfernt. Dateiinode, Zugriffsrechte, ACLs und erweiterte Attribute bleiben durch die Aktualisierung derselben Datei erhalten. Ein exklusives Dateilock verhindert gleichzeitige Schreibvorgänge anderer NUP-Studio-Instanzen. Ein veralteter Dateistand wird vor dem Schreiben abgewiesen.

Auf SMB-Freigaben, die exklusives Umbenennen nicht unterstützen, wird das vollständige Protokoll in einem kleinen, nicht leeren Ordner unter demselben `.pending`-/`.committed`-Namen atomar veröffentlicht. Ein vorhandenes Protokoll wird nicht ersetzt. Speichern, Abbruch und Wiederherstellung verwenden dieselben Inhalts-, Identitäts- und Prüfsummenkontrollen; ältere Protokolldateien bleiben lesbar. Auch Dateiänderungen und Reparaturen verwenden diese Ablage. Es entsteht keine vollständige Sicherung der NUP. Nach erfolgreichem Abschluss oder Rücknahme wird das temporäre Protokoll samt Ordner entfernt.

Bei einem Fehler wird die Änderung zurückgenommen. Wird die App während des Schreibens beendet, stellt sie beim nächsten Öffnen nach Bestätigung oder im automatischen Modus anhand des Protokolls den vorherigen Stand wieder her oder übernimmt einen bereits als abgeschlossen markierten Stand. NUP und verbliebenes Protokoll dafür zusammen im selben Ordner lassen und die NUP bis zur Wiederherstellung nicht umbenennen. Das ist kein atomarer Austausch der gesamten Datei; andere Programme sollten sie während des Speicherns nicht verändern. Eine vollständige Garantie gegen Stromausfall oder defekte Speichermedien ist damit nicht verbunden.


Ressourcenlimits: 256 MiB TOC, 64 MiB Metadaten pro Paket und insgesamt 256 MiB Metadaten, 256 Verzeichnisebenen, 128 MiB maximales Zstandard-Fenster. Die Dateigröße selbst hat kein solches RAM-Limit. Namenskollisionen durch Groß-/Kleinschreibung oder Unicode-Normalisierung werden beim Entpacken konservativ abgewiesen. Es wird kein freier Speicherplatz reserviert; Schreibfehler werden gemeldet und temporäre Ausgaben entfernt.

Beim **Hinzufügen/Entfernen von Dateien** wird nur das Inhaltsverzeichnis neu aufgebaut. Nur neue Dateien werden komprimiert und angehängt; vorhandene komprimierte Inhalte bleiben bytegleich. Wächst das Inhaltsverzeichnis in belegte Datenbereiche hinein, werden die betroffenen Datenblöcke unverändert ans Ende verschoben. Eine vollständige NUP-Kopie ist nicht erforderlich; bei einem großen betroffenen Datenblock kann dennoch entsprechend viel kopiert werden. Entfernen löscht die Einträge, verkleinert die NUP aber nicht und ist kein sicheres Löschen der alten Datenbytes.

Die Vorbereitung benötigt temporären Platz nur für die neuen komprimierten Dateien. Ein separates, gestreamtes Wiederherstellungsprotokoll sichert den überschriebenen Dateianfang und die neue TOC, maximal etwa 513 MiB. Es wird vor dem ersten Container-Schreibzugriff veröffentlicht und nach Prüfung entfernt. Verschobene Bytes werden zurückgelesen und verglichen; neue Dateien werden vollständig per SHA-256 geprüft. Abbruch und Wiederherstellung verwenden dieselbe Inode und ein exklusives Lock. Für ein verbliebenes `.nup-files-….pending`/`.committed` gelten dieselben Hinweise zur gemeinsamen Aufbewahrung und zu Stromausfall wie beim Metadaten-Protokoll. Bibliotheksvorschauen stellen keine Protokolle automatisch wieder her.

Die gemeinsame Übernahme verwendet für reine Metadatenänderungen eines einzelnen Pakets weiter das kleine Metadaten-Protokoll. Kombinierte Datei-/Metadatenänderungen und Änderungen an mehreren Paketen verwenden eine gemeinsame begrenzte Datei-Transaktion. Sie hängt neue Daten/Metadaten an, baut bei Dateiänderungen die TOC einmal neu auf und schützt den überschriebenen Anfang im bestehenden gestreamten Rücknahmeprotokoll. Vorhandene Spielinhalte werden nicht neu komprimiert; nur Blöcke, die durch eine wachsende TOC überdeckt würden, müssen an das Dateiende verschoben werden. Entfernen verkleinert die NUP nicht. Nach nachgewiesener Rücknahme wird der Entwurf auf die neue Dateirevision gesetzt, damit ein erneuter Versuch möglich bleibt; fremde Änderungen werden nicht stillschweigend übernommen.

## Diagnose und direkte Reparatur

Die Diagnose prüft ausgewählte echte `exefs/main.npdm`- und `meta/*.cnmt`-Dateien einschließlich ihrer gespeicherten SHA-256-Werte. Nur eindeutige, untereinander passende Angaben werden übernommen. NPDM-Offsets werden aus dem META-Header gelesen; Dateinamen oder eine gefundene Zeichenfolge allein reichen nicht als Beleg. `0100…`/`0400…` werden nicht pauschal umgeschrieben. Widersprüchliche Belege, eine beschädigte TOC-Prüfsumme oder nicht eindeutig auflösbare Mehrfach-Basispakete sperren die Reparatur. Die normale Öffnen-/Bearbeiten-Prüfung bleibt strikt; Diagnose-Snapshots sind für normale Schreibaktionen gesperrt.

Bei **„Unbenutzte Kindknotenplätze“** kann die Diagnose eine versehentlich auf 0 gesetzte Eintragszahl eines direkten Paket-Ordners `/romfs` wiederherstellen. Dessen deklarierter Startplatz muss exakt eine vollständige unbenutzte, zusammenhängende Spanne verankern und genau einem leeren RomFS zugeordnet sein. Danach müssen alle Knoten wieder genau einmal erreichbar, Namen sortiert, Bereiche gültig und sämtliche übrigen Strukturprüfungen erfolgreich sein. Das korrigiert den Kirby-Fehlertyp ohne Raten anhand von Dateinamen. Echte leere Ordner bleiben leer. Fehlende Daten, mehrdeutige Zuordnungen, nicht-null abgeschnittene Eintragszahlen, Zyklen oder sonstige Strukturfehler bleiben gesperrt.

Eine bestätigte Reparatur schreibt ausschließlich geänderte 64-Byte-Paketdatensätze, belegte 4-Byte-RomFS-Eintragszahlen und den 128-Byte-Header. Alle Spieldaten, Metadaten-TLVs und Dateioffsets bleiben erhalten. Die interne NCM-Version kann anders aussehen als die angezeigte Version; Letztere bleibt unverändert. Vor dem Schreiben werden Vorschau, Dateirevision und Belege erneut geprüft. Ein begrenztes `.nup-repair-….pending`/`.committed`-Protokoll (maximal 590.168 Byte bei zusammen 4096 Korrekturen) schützt die Schreibbereiche. Das Format v2 enthält explizite Datensatzlängen; Paket-Protokolle aus v1 bleiben lesbar. Eine Wiederherstellung prüft RomFS-Offsets und Eintragszahlen erneut gegen den ursprünglichen Dateibaum, bevor sie schreibt. Bei Abbruch wird zurückgenommen; beim erneuten Öffnen nach einem Prozessabbruch wird der frühere Stand wiederhergestellt oder ein bereits abgeschlossen markierter Stand behalten. NUP und verbliebenes Protokoll dafür gemeinsam im selben Ordner lassen und nicht umbenennen. Es gibt keine Garantie gegen Stromausfall/Medienfehler und keine automatische Reparatur beschädigter Spielinhalte oder Bestätigung eines Spielstarts.

Diagnose-Limits: 4 MiB unkomprimiert/8 MiB gespeichert je Belegdatei, zusammen 64 MiB Lese-/Ausgabebudget und höchstens 256 Belegdateien. Ein überschrittenes Limit sperrt die Reparatur. Die Vorschau und Bibliotheksvorschauen stellen keine Protokolle automatisch wieder her; das normale erneute Öffnen übernimmt die Wiederherstellung.

## Tests

Mit **⌘U** in Xcode oder:

```sh
xcodebuild -project NUPStudio.xcodeproj -scheme NUPStudio \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath ../../builds/NUPStudio test
```

Die Tests benötigen weder Netzwerk noch Python. Kleine eingebettete Referenzcontainer wurden mit dem unveränderten Python-Original erzeugt; darunter ist ein Zstandard-Streaming-Frame mit 270 MiB unkomprimiertem Inhalt. Spezifische Regressionstests prüfen sämtliche Standard-Kennungen, alte Profileinstellungen und alle App-Workflows trotz einer unbekannten Kennung 0. Weitere Fälle prüfen Roundtrips, Deduplizierung, Metadaten, Abbruch, beschädigte Container, unsichere Namen und vorhandene Ziele.

LZ4B-Regressionstests verwenden einen unabhängig formulierten LZ4-Block mit überlappender Rückreferenz und prüfen gemischte komprimierte/RAW-Blöcke, kurze Schlussblöcke, Entpacken, Metadatenänderungen, große Offsettabellen, Abbruch sowie beschädigte Header, Tabellen, Blockgrößen und Hashes.

Dateibearbeitungstests decken Hinzufügen/Entfernen über mehrere Pakete, geteilte Datenblöcke, erhaltene Metadaten und gespeicherte Bytes, Kollisionen, fremde Dateistände, Locks, Abbruch, unterbrochene Schreibphasen und widersprüchliche Protokolle ab. Ein synthetischer 4-GiB-Sparse-Fall prüft Struktur, unveränderten Originaloffset, Sentinel und geringen belegten Speicher; dessen künstlicher Original-Payload wird nicht vollständig gehasht. Normale Testcontainer werden vollständig geprüft.

## Aufbau und Lizenzen

`Sources/Core` enthält den Swift-Dateikern, `Sources/Views` die SwiftUI-Oberfläche, `Sources/Stores` den Zustand und die Hintergrundaufträge. AppKit unterstützt unter anderem Dateidialoge, Bildvorschau, Finder-Anzeige und die rote Auswahl in der nativen Bibliothekstabelle.

- NUP-Format und Referenz: [a55uka/nup](https://github.com/a55uka/nup), Stand `d40d9cfa50792ba8021d2967d994d1b1c25d62b0`, MIT; siehe `Licenses/NUP-MIT.txt`.
- Zstandard 1.5.7: [facebook/zstd](https://github.com/facebook/zstd/tree/v1.5.7), Stand `f8745da6ff1ad1e7bab384bd1f9d742439278e99`, BSD; siehe `Licenses/Zstandard-BSD.txt`. Die benötigten Bibliotheksquellen liegen unter `Vendor/zstd`; sie wurden nicht funktional verändert.
