# NUP Studio-Hilfe

## Schnellstart <!-- start -->

Eine `.nup` ist ein Container. Darin können das Basisspiel, mehrere Updates und Zusatzinhalte (DLC) liegen. Jedes dieser Pakete kann eigene Dateien, Titel und Cover haben.

### Was möchtest du tun?

1. **Spiele durchsuchen** · Öffne mit **⇧⌘O** deinen NUP-Ordner. Die Bibliothek liest auch Unterordner ein. Der Scan lässt die Originale unverändert.
2. **Ein Spiel bearbeiten** · Öffne eine NUP mit **⌘O** oder ziehe sie ins Fenster. Wähle oben das Paket und dann **Inhalte** oder **Metadaten**.
3. **Eine NUP erstellen** · Wechsle mit **⌘N** zu **Erstellen**. Wähle einen entpackten Dump als Quelle, prüfe die Vorschläge und speichere die NUP außerhalb des Dump-Ordners.
4. **Speicherplatz sparen** · Wähle in der Bibliothek ein oder mehrere Spiele und klicke auf **Konvertieren …**. Probiere zunächst Zstandard auf Stufe 3 und behalte die Originale.

### Wann ändert sich das Original?

**Nur ansehen und prüfen** · Wähle vor dem Öffnen **Container → NUP diagnostizieren / reparieren …** mit **⇧⌘D**. Die Diagnose zeigt eine Vorschau. Schließe sie, wenn du keine Änderung möchtest.

Unter **Einstellungen → NUP-Dateien öffnen** ist **Vor Reparaturen nachfragen** voreingestellt. Prüfe den Vorschlag und bestätige die Reparatur oder schließe die Vorschau. Auch die Wiederherstellung einer unterbrochenen Änderung erfordert eine Bestätigung.

**Nur DLC-Verweise automatisch reparieren** korrigiert beim Öffnen das Inhaltsverzeichnis der Originaldatei. Das gilt für jedes Spiel, wenn eine zweite Tabelle zusätzliche Dateien im Basisspiel aufführt und alle geänderten Einträge eindeutig zu einem vorhandenen DLC gehören. Die App vergleicht dafür die internen Pfade und Dateieinträge beider Tabellen. Für andere Reparaturen fragt sie nach. Ein Bibliotheksscan ändert die Datei nicht.

**Nur lesen** sperrt die Bearbeitung beim nächsten Öffnen. Eine lesbare NUP kannst du weiterhin prüfen und entpacken. Separate Bibliotheksaktionen bleiben verfügbar. **Automatisch reparieren** erlaubt beim Öffnen die Wiederherstellung sowie eindeutige Korrekturen an Aufbau, Paket-UUID, Sortierung und durch `main.npdm` belegten Titel-IDs im Original. Metadatenänderungen bestätigst du gesondert.

**Übernehmen** speichert deinen Entwurf im Original. **Speichern unter …** erstellt eine neue NUP. Bei einer Stapelkonvertierung kannst du das endgültige Löschen der Originale gesondert aktivieren.

### Im Handbuch suchen

Gib links einen Begriff wie **Nicht prüfbar**, **NAS** oder **LZ4B** ein. Die Suche durchsucht auch den Text der Kapitel. Wähle ein Ergebnis links aus. Mit **Esc** im Suchfeld löschst du die Suche.

## Bibliothek und Auswahl <!-- library -->

### Offline arbeiten und Änderungen erkennen

Bei aktivem Bibliothekscache bleiben die zuletzt erfassten Dateinamen, Informationen und kleinen Cover auch nach dem Trennen eines Laufwerks sichtbar. **Offline** kennzeichnet den gespeicherten Stand. Mit **Filter → Nur verfügbare Dateien** begrenzt du deine Auswahl auf erreichbare NUPs. Nach dem Wiederverbinden kannst du den Ordner bei Bedarf manuell neu einlesen.

Beim Start erscheinen gespeicherte Einträge zuerst als offline. Die Ordner werden unabhängig voneinander abgeglichen. Im Ordnermenü siehst du den letzten erfolgreichen Abgleich. **Nur manuell** überspringt automatische Abgleiche auch nach dem Aufwachen und gilt für verschachtelte Bibliotheken gemeinsam. Mit **Jetzt aktualisieren** liest du den Ordner bei Bedarf ein. Die Statistik aktualisiert sich, während Metadaten eintreffen.

Unter **Einstellungen → Bibliothek und Netzwerk** wählst du für Netzlaufwerke ein Intervall zwischen 2 und 60 Minuten. Voreingestellt sind 10 Minuten. Nach langsamen oder fehlgeschlagenen Abgleichen verlängert sich die Pause auf bis zu zwei Stunden. Du kannst jederzeit manuell aktualisieren. Die automatische Überwachung lässt sich abschalten. Beim Start lädt die App weiterhin die gespeicherte Bibliothek. Laufende Aufträge haben Vorrang.

**Langsame Zugriffe protokollieren** ist standardmäßig aus. Aktiviere die Option bei Bedarf und filtere in der macOS-Konsole nach dem Subsystem de.local.nupstudio und der Kategorie NAS. Erfasst werden Vorgang und Dauer ab zwei Sekunden, auch bei lokalen Laufwerken. Dateinamen und Pfade werden nicht protokolliert.

### Sammlungen, Details und Speicher

Öffne **Filter → Intelligente Sammlungen → Neue Sammlung …**. Vergib einen Namen und kombiniere Größe in GB, Version, Kompression und fehlende Metadaten. Eine Datei muss alle gewählten Bedingungen erfüllen. Ein Beispiel ist eine Sammlung für unkomprimierte Spiele ab 10 GB.

Wähle ein Spiel und blende rechts die Details ein. Dort findest du Basispakete, Updates und DLCs. Für **Dateien vergleichen …** wählst du zwei verfügbare NUPs. Der schnelle Vergleich verwendet Pfade, Dateigrößen und gespeicherte Prüfsummen. Die vollständige Prüfung liest auch die Inhalte.

Öffne den Bereich **Speicher** in der Statistik. **Ersparnis schätzen** testet auf Wunsch Stichproben verfügbarer RAW-Spiele mit Zstandard auf Stufe 3. Das Ergebnis ist eine Schätzung. Die Größe der endgültigen Ausgabe kann abweichen.

Mit **⇧⌘O** fügst du einen oder mehrere Ordner hinzu. Über das Ordnersymbol mit dem Plus kannst du Laufwerke hinzufügen oder aus der Ansicht entfernen. Die Dateien bleiben dabei erhalten. Die App merkt sich die Ordner. Verbinde fehlende Laufwerke und drücke **⌘R**, um sie erneut einzulesen.

### Favoriten und Kategorien

Markiere Spiele und öffne **Aktionen** oder das Kontextmenü. Wähle **Zu Favoriten hinzufügen** oder **Kategorien → Neue Kategorie …**. Eine Datei kann in mehreren Kategorien stehen. Ein zweiter Klick auf einen gesetzten Haken hebt die Zuordnung auf. **Filter** kombiniert Bibliotheksordner, Favoriten, Kategorie und Kompression. Zugehörigkeiten sind lokal pro Dateipfad gespeichert.

### Statistik und Vergleich

Öffne das Diagrammsymbol neben **Aktionen**. Wähle die ganze Bibliothek oder die markierten Dateien. Die Statistik zählt Spiele nach Titel-ID und DLC-Pakete je NUP. Die Ersparnis vergleicht entpackte Dateigrößen mit der tatsächlichen Größe der NUPs. Unter **Versionen** siehst du mehrere Ausgaben derselben Titel-ID. Klicke in der Liste oder Coveransicht auf das gelbe Warndreieck. Du siehst, welche Metadaten fehlen oder warum sie nicht gelesen werden konnten.

**Automatisch aus NUP ergänzen** liest die Anwendungsdaten und Original-Icons des Spiels. NUP Studio merkt fehlende Angaben zu Titel, Publisher, angezeigter Version und Cover im Entwurf vor, soweit sie in der NUP enthalten sind. Vorhandene Angaben bleiben erhalten. Prüfe die Ergänzungen und speichere mit **Übernehmen**.

Mit **Metadaten korrigieren …** öffnest du den Entwurf für dieses Spiel. Fehlt die angezeigte Version, ist das neueste Update vorausgewählt, sofern vorhanden. Speichere mit **Übernehmen**. Bei Lesefehlern oder einer fehlenden Titel-ID als einzigem Problem öffnest du stattdessen die Diagnose.

Wähle **Gleiche Inhalte → Inhalte vergleichen**. Die App vergleicht Paketarten, interne Pfade, Größen und gespeicherte Prüfsummen. Nur mögliche Treffer liest und prüft sie vollständig per SHA-256. Unterschiedliche Dateinamen, Cover, NUP-Metadaten und Kompression sind möglich. Das Lesen kann auf einem NAS dauern. Die App löscht keine Duplikate.

### Ordner benennen und Änderungen zurücknehmen

**Aktionen → Spielordner umbenennen** schlägt den Spieltitel aus der NUP als Ordnernamen vor. Kontrolliere die Liste und bestätige sie. Der Bibliotheksordner selbst, offene oder reservierte Pfade sowie Ordner mit weiteren Dateien bleiben unverändert. Eine Finder-Datei namens .DS_Store ist zulässig.

Unter **Aktionen → Umbenennung rückgängig machen** findest du die letzten zehn Umbenennungsvorgänge für Dateien und Ordner. Wähle einen Vorgang, prüfe die ursprünglichen Namen und bestätige **Rückgängig**. Die App speichert nur Pfade und Dateimerkmale. Sie überspringt geänderte Dateien und belegte Ziele.

### Bibliotheksübersicht und Abgleich

Klicke links neben Liste und Coveransicht auf **Bibliotheksübersicht**. Die Übersicht zählt Spiele einmal pro Titel-ID und zeigt die Größe aller NUPs. Die Ersparnis bezieht sich auf die NUPs mit bekannter entpackter Größe. Klicke auf einen Zustand, **Mehrfache Titel-IDs** oder einen Ordner, um die zugehörigen Dateien zu sehen. Das ersetzt die bisherige Suche, Filter und Auswahl. **Reparatur möglich** verlangt eine abgeschlossene Prüfung mit Korrekturvorschlag und ohne Dateifehler für den geladenen Dateistand.

Füge über das Ordnersymbol zwei getrennte Bibliotheksordner hinzu. Öffne **Bibliotheken abgleichen …** in der Übersicht oder unter **Aktionen**. Wähle Quelle und Ziel. Der Doppelpfeil vertauscht die Richtung. Die Vorschau nutzt den geladenen Stand. Klappe eine Zeile für Pfade und Paketangaben auf. Auch unterschiedliche DLC-IDs oder DLC-Versionen bei gleicher Anzahl werden erkannt. Gleiche Paketstände sind kein Nachweis identischer Dateiinhalte.

Wähle fehlende Titel einzeln oder gemeinsam aus. **Auswahl kopieren …** zeigt den Platzbedarf und den Zielordner vor der Bestätigung. Die Kopien liegen direkt im Zielordner mit ihrem bisherigen Dateinamen. Mehrdeutige Titel, Namenskonflikte und vorhandene Versionen werden ausgelassen. Bei Offline-Ordnern oder unvollständigem Zielbestand ist das Kopieren gesperrt. Lies die Ordner bei Änderungen mit **⌘R** erneut ein.

Vor dem Schreiben prüft NUP Studio den Zielbestand und den verfügbaren Platz, falls das Laufwerk ihn meldet. Es vergleicht die SHA-256-Prüfsummen der Quelle und der zurückgelesenen Kopie und prüft die entpackten Inhalte, bevor es die Kopie freigibt. Die vollständige Prüfung kann bei großen NUPs auf dem NAS länger dauern. Ein Abbruch lässt abgeschlossene Kopien stehen. Originale und vorhandene Zieldateien bleiben unverändert.

**Zuletzt hinzugefügt** im Sortiermenü und die Spalte **Hinzugefügt** zeigen, wann der lokale Bibliothekscache einen Pfad erstmals erfasst hat. Alte Einträge ohne Datum stehen am Ende. Umbenennen oder erneutes Hinzufügen nach dem Entfernen kann ein neues Datum ergeben. Das Leeren des Caches entfernt auch diese Angaben.

### Ein Spiel finden

Zuerst erscheinen Dateinamen und Größen. Titel, Cover und Kompression folgen im Hintergrund. Ein Strich kann bedeuten, dass die Angaben noch geladen werden. Warte bei einem Netzlaufwerk kurz, bevor du filterst.

Mit **⌘F** suchst du nach Spielname, Dateiname, relativem Pfad, Publisher, Version oder Titel-ID. Mehrere Wörter müssen gemeinsam passen. Zum Beispiel findet `Rennen 1.10` auch einen Titel mit „Rennen“ im Namen und „1.10“ im Versionsfeld. Für die Haupt-ID reichen vier zusammenhängende Hexadezimalstellen. Eine vollständige ID findet auch Updates und DLCs in den geladenen Paketinformationen.

Über das **Pfeilsymbol neben dem Filter** sortierst du Liste und Cover nach Pfad, Spielname, Größe, Änderungsdatum, Version, DLC-Anzahl oder Publisher. Wähle die Richtung im selben Menü. Unter **Spalten** kannst du in der Liste weitere Angaben einblenden. **Spalten zurücksetzen** stellt die Ausgangsansicht wieder her.

**Filter → Zustand** zeigt zum Beispiel Spiele ohne Cover, NUPs mit Dateifehlern oder Offline-Einträge. Das Diagrammsymbol öffnet die Statistik. Klicke unter **Zustand der Bibliothek** auf eine belegte Zeile, um genau diese Dateien zu sehen. Die Aktion ersetzt die bisherige Suche, Filter und Auswahl. Für eine Teilauswahl siehst du nur die Zahlen.

Der Prüfstatus stammt aus dem lokalen Verlauf. **Vollständig geprüft** gilt für einen zum geladenen Dateistand passenden erfolgreichen Prüfeintrag. Bei neuen oder geänderten Dateien kann **Prüfung ausstehend** erscheinen. **Mit Dateifehlern** setzt eine abgeschlossene Prüfung mit Dateifehlern voraus. Fehlende Metadaten und nicht erreichbare Laufwerke werden getrennt angezeigt. Mit **⌘R** aktualisierst du die Bibliothek nach Änderungen im Finder.

**Filter** lässt sich mit der Suche kombinieren. RAW zeigt vollständig unkomprimierte NUPs. Zstandard und LZ4B zeigen auch gemischte NUPs mit dem jeweiligen Verfahren.

**Nur doppelte Titel-IDs** vergleicht die Basis-Titel-IDs in der Bibliothek. Prüfe vor dem Aufräumen Pfade, Versionen und enthaltene DLCs. Zwei NUPs mit derselben ID können unterschiedliche Inhalte haben.

### Bibliothekscache

NUP Studio merkt sich Pfade, Dateistand, Titel, Titel-ID, Version, Kompression, DLC-Anzahl und kleine Cover lokal über Neustarts hinweg. Beim Öffnen der Bibliothek prüft es weiter die Ordner und Dateieigenschaften. Bei unveränderten Dateien kann es die gespeicherten Angaben wiederverwenden. Das Laufwerk muss erreichbar sein.

Unter **Einstellungen → Bibliothekscache** kannst du das Speichern und Lesen abschalten oder den Cache leeren. Die Datenbank belegt höchstens 64 MiB. Wenn ein NAS alte Daten meldet, leere den Cache und drücke **⌘R**. Die Spiele und der Vorschau-Cache des Finders bleiben dabei unverändert.

### Dateinamen aus Metadaten

Markiere eine oder mehrere NUPs und wähle **Umbenennen …**. Die App liest die aktuellen Metadaten. Prüfe die Vorschläge und entferne bei Bedarf einzelne Häkchen. Erst **Umbenennen** ändert die ausgewählten Namen im jeweiligen Ordner. Die letzte verwendete Vorlage gilt auch für den editierbaren Vorschlag beim Erstellen. Den Vorschlag kannst du unter **Einstellungen → Namensvorlage** abschalten und dort auch die Vorlage ändern.

Die Standardvorlage lautet **{title} [{id}] [{version}]-{codec}**. Du kannst zusätzlich **{dlc}** für die Anzahl der DLCs verwenden. Ein Beispiel ist **{title} [{id}] ({dlc} DLC)**. Die Endung .nup ergänzt die App selbst. Bei fehlendem Titel kannst du eine Vorlage ohne {title} verwenden.

Auf SMB-Freigaben ohne exklusives Umbenennen reserviert NUP Studio den Zielnamen kurz mit einer leeren Datei oder einem leeren Ordner. Die Spieldaten werden dabei nicht kopiert. Verändere die beteiligten Namen währenddessen auch auf anderen Geräten nicht.

Geöffnete, reservierte oder inzwischen geänderte Dateien bleiben erhalten. Bei Namenskonflikten und auf Laufwerken ohne sicheres Umbenennen überspringt die App den Eintrag. Ein Abbruch stoppt weitere Änderungen. Bereits umbenannte Dateien behalten ihren neuen Namen.

### Schnellvorschau mit der Leertaste

Wähle eine NUP im Finder und drücke die **Leertaste**. Du siehst verfügbare Angaben zu Titel, Cover, Publisher, Version, Titel-ID, Paketen, Updates, DLCs, Kompression und Dateigröße. Die Schnellvorschau liest höchstens 5 MiB und entpackt keine Spieldaten. Ein Strich bei der Kompression bedeutet, dass sich die Dateitabelle in diesem Rahmen nicht vollständig auswerten ließ. Die Leertaste funktioniert unabhängig von der automatischen Symbolvorschau.

### Spielcover im Finder

In Arbeit. Die Spielcover im Finder sind vorübergehend deaktiviert. Die Vorschau mit der Leertaste bleibt verfügbar. Die Cover in der Bibliothek bleiben sichtbar. Der Finder kann bereits gespeicherte Vorschaubilder weiterhin anzeigen.

### Mehrere Spiele auswählen

**⌘-Klick** fügt einzelne Einträge zur Auswahl hinzu oder entfernt sie. **⇧-Klick** wählt einen Bereich. Über **Alle auswählen** markierst du die angezeigten Einträge. Prüfe die Anzahl, bevor du eine Stapelaktion startest.

Mit einem Doppelklick öffnest du ein einzelnes Spiel. Über **Zur Bibliothek** oder **⌘2** gelangst du in derselben Sammlung wieder zu deiner Auswahl und Scrollposition.

## Metadaten prüfen <!-- metadata-check -->

**Nicht prüfbar** bedeutet, dass die App keine sichere Entscheidung über die Metadaten treffen konnte. Das allein sagt nichts über den Zustand der Spieldateien aus. Die Zeile unter dem Dateinamen nennt den Grund.

### So liest du das Ergebnis

**89/89 geprüft · 0 reparierbar · 0 repariert · 31 zu prüfen** bedeutet, dass der Durchlauf fertig ist. Bei 58 Dateien gab es keinen Änderungsvorschlag. 31 Einträge sind „Nicht prüfbar“ oder „Fehler“. Keine NUP wurde repariert.

**Keine Änderung** · Der Vergleich ergab keinen Korrekturvorschlag. Für die Prüfung aller Dateiinhalte nutze **Vollständig prüfen**.

**Reparierbar** · Zu dieser NUP liegt ein konkreter Vorschlag vor. Die Zeile nennt die betroffenen Pakete und Felder, etwa fehlende Sprachtitel oder abweichende Cover.

**Repariert** · Die bestätigten Änderungen wurden in der NUP gespeichert.

**Fehler** · Lesen, Prüfen oder Schreiben ist fehlgeschlagen. Lies den Hinweis unter dem Namen. Prüfe die Verbindung und die Zugriffsrechte, dann diagnostiziere die NUP einzeln.

### Was tun bei „Nicht prüfbar“?

**Keine vergleichbaren Anwendungsdaten im Paket.** Ein sichtbarer Titel oder ein vorhandenes Cover kann bereits in der NUP gespeichert sein. Für den Vergleich fehlt dann möglicherweise eine lesbare Originalquelle. Prüfe unter **Inhalte**, ob das richtige Paket eine `control.nacp` und passende `icon_*.dat` enthält. Bei Bedarf kannst du unter **Metadaten → Aus Quelle lesen** eine passende externe NACP auswählen.

**Bitte zuerst den Container einzeln diagnostizieren.** Öffne mit **⇧⌘D** die Diagnose, prüfe die Befunde und bestätige nur nachvollziehbare Korrekturen. Starte die Metadatenprüfung anschließend erneut.

### Mehrere NUPs reparieren

1. Wähle die NUPs in der **Bibliothek** und klicke auf **Metadaten prüfen**. Die Prüfung selbst schreibt nichts.
2. Blende bei Bedarf mit **Einträge ohne Änderungen ausblenden** die grünen Zeilen aus. Der Filter ändert nur die Anzeige.
3. Prüfe die Vorschläge. Bei 0 reparierbaren Dateien erscheint keine Schaltfläche für die Reparatur. Schließe einen offenen Entwurf zuerst mit **Übernehmen** oder **Verwerfen** ab und prüfe erneut.
4. Wähle die NUPs und die gewünschten Felder. **Nur Fehlendes ergänzen** behält vorhandene Texte und eigene Cover bei. **Ergänzen** schreibt die Vorschläge direkt in die ausgewählten Originale.
5. **Vollständig reparieren** kann auch Feldzuordnungen berichtigen und eigene Cover ersetzen. Prüfe die Vorschau und bestätige die Änderung. Die Zahl in Klammern zählt NUPs. Bei Abbruch bleiben abgeschlossene Änderungen erhalten.

## Titel, Sprachen und Cover <!-- metadata -->

### Sprach-Icons und fehlende Cover

Öffne **Metadaten → Sprach-Icons …**. Prüfe Bilder, Sprachkürzel und Auflösung. Über **Fehlende Cover ergänzen** wählst du eine passende NUP oder einen Dump mit main.npdm. Die Titel-ID muss eindeutig passen. Original-Icons aus dem Spiel haben Vorrang. Die Ergänzung füllt nur leere Plätze. Kontrolliere die Vorschau und wähle **Vormerken** und danach **Übernehmen**.

### Daten zwischen NUPs übertragen

Unter **Import und Export → Metadaten und Cover** speicherst du Textfelder und Sprachtitel als JSON. Ein Import setzt dieselbe Titel-ID, Paketart und interne Version voraus. Ausgefüllte Werte ersetzen die entsprechenden Felder im Entwurf. Leere Felder lassen die bisherigen Werte stehen.

Exportiere das Standardcover oder ein Sprach-Cover separat als Bild. Nutze zum Import die Bildauswahl beim jeweiligen Cover. Prüfe den Entwurf und klicke auf **Übernehmen**, um die NUP zu ändern.

Wähle oben das richtige Paket. Basis und Update können unterschiedliche Titel, Versionen und Bilder haben. Öffne **Metadaten** und prüfe danach jeweils den Entwurf.

### Originaldaten aus dem Spiel lesen

**Aus Quelle lesen → Aus diesem Paket lesen** ergänzt fehlende Angaben aus den Anwendungsdaten. Eine `control.nacp` kann Titel, Publisher, angezeigte Version und Sprachtitel liefern. Passende Dateien wie `icon_German.dat` enthalten sprachabhängige Icons. Andere DAT-Dateien können ganz normale Spieldaten sein.

**Original-Icons haben Vorrang.** Ein lesbares Original kann ein selbst ausgewähltes Cover auch bei gleicher oder geringerer Auflösung ersetzen. Fehlt das Original für eine Sprache, bleibt ihr bisheriges Cover bei der Reparatur erhalten. Prüfe vor dem Speichern die Vorschau.

**Mehrere Editionen** · Liegen Varianten etwa in `control/` und `control/Acd_1/`, prüfe den vorgeschlagenen Pfad. Die App bevorzugt eine passende eingebettete NACP. Ein zugehöriges Update nutzt die Edition der Basis und liest die eigenen Dateien. Bei unklarer Zuordnung bleibt die automatische Auswahl aus.

### Fehlende Felder selbst ergänzen

Mit **NACP-Datei auswählen …** kannst du die passende `.nacp` aus deinem Dump lesen. Über **Bild auswählen …** fügst du ein PNG oder JPEG hinzu. **Cover kopieren** überträgt Bilder zwischen Paketen derselben NUP. In der Bibliothek legt **Cover vormerken** das Bild im Entwurf ab.

**14 Sprachen ergänzen** füllt leere Einträge mit dem aktuellen Titel und Cover dieses Pakets. Vorhandene Übersetzungen und Bilder bleiben erhalten. Die Funktion erzeugt keine Übersetzungen und schaltet im Spiel keine zusätzlichen Sprachen frei.

**Angezeigte Version** ist der sichtbare Text, etwa 1.0.2. Die interne NCM-Version gehört zur Paketidentität und kann weiterhin 0.0.0 lauten. Ohne passende CNMT lässt sich daraus allein keine andere interne Version ableiten.

## Bearbeiten und speichern <!-- edits -->

Ein Entwurf sammelt die Änderungen aller Pakete einer geöffneten NUP. Du kannst Titel, Publisher und Cover nacheinander bearbeiten und zwischen Paketen wechseln. Leere Textfelder entfernen die jeweilige Angabe beim Speichern.

### Dateien austauschen

1. Öffne **Inhalte** und wähle Paket und Zielordner aus.
2. Merke die alte Datei zum Entfernen vor. Sie erscheint durchgestrichen. Mit **Entfernen zurücknehmen** hebst du die Vormerkung auf.
3. Füge die Ersatzdatei im selben Ordner unter demselben Namen hinzu. Ein Plus kennzeichnet neue Dateien. Lass die Quelldatei bis zum Speichern unverändert.

### Den Entwurf abschließen

**Übernehmen (⌘S)** schreibt alle vorgemerkten Änderungen in die Original-NUP. Für reine Metadatenänderungen wird das Spiel dabei nicht neu gepackt.

**Speichern unter … (⇧⌘S)** legt eine vollständige neue NUP mit deinen Änderungen an. Plane Platz für die gesamten Spielinhalte ein. Das Original bleibt beim Speichern unter einem neuen Namen erhalten.

**Verwerfen** entfernt die noch offenen Änderungen für alle Pakete. Bereits gespeicherte Änderungen bleiben bestehen. Ein erzwungenes Beenden kann einen ungespeicherten Entwurf verlieren.

**Speichern ist gesperrt?** Beachte die Meldung in der Entwurfsleiste. Prüfe die markierten Felder und die Schreibrechte. Bei einem Hinweis auf eine geänderte Originaldatei siehe „Fehler beheben“.

## Prüfen und reparieren <!-- verify -->

### Befunde vergleichen

**Vorher und nachher** zeigt die vorgeschlagenen Metadatenänderungen vor der Reparatur. Bei „Nicht prüfbar“ steht der konkrete Grund beim Eintrag. Nach einer vollständigen Prüfung kannst du Dateifehler anhand von Pfad, Paketnummer oder Fehlermeldung suchen. Beim Erstellen prüft NUP Studio automatisch alle Dateiinhalte per SHA-256, bevor es die fertige NUP freigibt.

### Die Sammlung prüfen

Wähle in der Bibliothek **Aktionen → Gesamte Bibliothek vollständig prüfen** oder **Auswahl vollständig prüfen**. Die erste Variante umfasst auch ausgefilterte Einträge der geladenen Bibliotheken. Verbinde vorher alle Laufwerke und aktualisiere die Liste. Die Prüfung liest die Spieldaten und meldet Fehler, ohne Reparaturen auszuführen.

Bei früherem Erfolg prüft die App zunächst Dateikennung, Größe, Zeitstempel, Kopfbereich und offene Rücknahmeprotokolle. Stimmen die Angaben überein, zeigt der Bericht das Datum der letzten erfolgreichen Prüfung. Wenn du auch unbemerkte Schäden am Datenträger ausschließen möchtest, nutze **Alle erneut vollständig prüfen**. So werden auch unveränderte Dateien erneut gelesen.

**Bericht exportieren …** speichert CSV für Tabellen oder HTML für den Browser. Auch bei aktivem Anzeigefilter enthält der Export alle abgeschlossenen Ergebnisse einschließlich Pfaden, Prüfdaten und verfügbaren Fehlerdetails. Beachte die enthaltenen persönlichen Pfade beim Teilen.

### Welche Prüfung brauche ich?

**Struktur prüfen** im Menü **…** kontrolliert den Aufbau des Containers. Damit kannst du eine große NUP zuerst schnell auf strukturelle Probleme untersuchen.

**Vollständig prüfen (⇧⌘R)** liest die gespeicherten Dateien, dekomprimiert sie bei Bedarf und vergleicht ihre SHA-256-Prüfsummen. Bei einzelnen Fehlern prüft die App weiter. Ist der Dateibaum unlesbar, kann die vollständige Prüfung blockiert sein.

**Metadaten prüfen** in der Bibliothek vergleicht Angaben wie Titel und Cover. Auch bei 0 Dateifehlern kann eine Metadatenkorrektur sinnvoll sein.

### Beschädigte Dateien aus einer zweiten NUP wiederherstellen

1. Öffne die beschädigte NUP und wähle **Vollständig prüfen (⇧⌘R)**. Im Bibliotheksbericht führt **Erneut prüfen und mit zweiter NUP reparieren …** zur gleichen Prüfung.
2. Klicke bei Dateifehlern auf **Zweite NUP wählen …** und wähle eine intakte Kopie. Die Tabelle zeigt pro Datei, ob Titel-ID, Paketart, interne Version, Pfad, Größe und SHA-256 passen. NUP Studio liest die Ersatzdaten zur Kontrolle. Die Kompression darf abweichen.
3. Sobald alle beschädigten Dateien passenden Ersatz haben, wähle **Reparierte Kopie sichern …**. Nimm einen freien Namen und plane Platz für die ganze NUP ein. Beide Eingaben bleiben unverändert. Die neue NUP behält Metadaten und Cover des Originals. NUP Studio prüft alle Dateien der Kopie vor dem Abschluss.

Die Reparatur braucht ein lesbares, geprüftes Inhaltsverzeichnis mit den ursprünglichen Prüfsummen. Fehlen diese Angaben, lässt sich der richtige Inhalt nicht sicher bestimmen.

### Einen Befund bearbeiten

1. Öffne **Container → NUP diagnostizieren / reparieren …** mit **⇧⌘D** und wähle die NUP. Das geht auch, wenn sie sich normal nicht öffnen lässt.
2. Vergleiche Paket, Pfad und Vorschlag. `exefs/main.npdm` kann die Programm-ID belegen. `meta/*.cnmt` kann Paketart und interne Version belegen. Der Dateiname allein reicht dafür nicht.
3. Beende offene Entwürfe und prüfe erneut. **Auswahl reparieren** schreibt die bestätigten Korrekturen ins Original. Für einzelne Befunde gibt es **UUID reparieren** oder **Containeraufbau reparieren**. Für beschädigte Dateiinhalte gibt es die separate Reparatur mit einer zweiten NUP.
4. Kontrolliere danach mit **⇧⌘R** die Dateien. **Prüfergebnis** zeigt den letzten Bericht. Mit **In Dateiliste auswählen** findest du betroffene Pfade, ohne Dateien zu löschen.

### Was ist mit UUID und RomFS?

Die UUID ist eine Kennung des Containers. Eine Abweichung zur Pakettabelle lässt sich unter bestimmten Bedingungen korrigieren. Die Titel-ID kennzeichnet dagegen den Programmtitel des Pakets.

Bei **Unbenutzte Kindknotenplätze** kann **/romfs wieder verbinden** vorhandene Dateien wieder zuordnen, wenn die Zuordnung eindeutig ist. Ein tatsächlich leerer Ordner bleibt leer. Widersprüchliche Belege sperren unsichere Änderungen.

## Eine NUP entpacken <!-- extract -->

**Gesamte NUP entpacken … (⇧⌘E)** schreibt alle Pakete in einen neuen Dump-Ordner. Wähle ein Ziel mit ausreichend Platz für die entpackten Daten. Die App prüft die Dateien beim Entpacken per SHA-256.

Vor dem Entpacken, beim Speichern einer Kopie und beim Export prüft NUP Studio das Ziel und den verfügbaren Platz, sofern das Laufwerk ihn meldet. Auf SMB kann die App den Zielnamen kurz reservieren. Ändere ihn währenddessen auch auf anderen Geräten nicht.

### Auswahl entpacken

Markiere Dateien oder Ordner im aktiven Paket. Mit **Auswahl entpacken …** in der Werkzeugleiste, im Kontextmenü oder unter **…** speicherst du sie mit ihren ursprünglichen Pfaden in einem neuen Ordner. Ein ausgewählter Ordner enthält auch bei aktiver Suche alle Unterordner und Dateien. Überlappende Auswahlen werden nur einmal geschrieben. Die App verwendet den gespeicherten Stand. Neu vorgemerkte Dateien müssen zuerst übernommen werden.

### Warum ist der Ordner so klein?

Bei manchen Spielen enthält die Basis nur wenige Dateien. Wenn du beispielsweise nur 55 MB siehst, vergleiche oben die entpackten Größen aller Pakete. Der Großteil kann im Update liegen.

Im Ziel findest du das Basisspiel unter `base/`, Updates unter `updates/<Version>/` und DLCs unter `dlc/<Titel-ID>/<Index>/`. Die Pakete bleiben getrennt. Vergleiche die Summe der Ordner mit der entpackten Größe.

### Nur einen Teil speichern

Wähle oben das Paket und im Menü **…** die Aktion **Nur ausgewähltes Paket entpacken …**. Für eine einzelne Baumstruktur gibt es **Nur ExeFS entpacken …** für Programmdateien und **Nur RomFS entpacken …** für Spieldaten. Verfügbare Optionen hängen vom Paket ab.

## Aus einem Dump erstellen <!-- create -->

1. Wechsle mit **⌘N** zu **Erstellen**. Ziehe den obersten Dump-Ordner ins Fenster oder wähle ihn über **Auswählen …**. Er muss bereits unverschlüsselte Dateien enthalten.
2. Prüfe Titel, Publisher, Version, Icon und Sprachen. Die App liest passende NACP- und Icon-Dateien ein. Eine leere Titel-ID kann sie aus `main.npdm` übernehmen. Eine manuelle Titel-ID hat 16 Hex-Zeichen.
3. Wähle unter **Kompression und Format** RAW, Zstandard oder LZ4B. Entscheide, ob du `.listing`-Dateien behalten möchtest. Die **Größenvorschau** hilft bei der Wahl des Ziels.
4. Klicke auf **Container erstellen …** und speichere die NUP außerhalb der Quelle. Lasse die Quelldateien bis zum Ende des Auftrags unverändert.

### So ordnest du die Ordner an

**Nur Basis** · Der gewählte Ordner kann direkt `exefs/` und `romfs/` enthalten. Für eine Sammlung mit mehreren Paketen liegen sie häufig unter `base/exefs/` und `base/romfs/`.

**Update** · Ein Ordner wie `updates/458752/romfs/` enthält die Dateien einer internen Version. Die Zahl im Ordnernamen kann sich vom angezeigten Versionsnamen unterscheiden.

**DLC** · Ein Pfad wie `dlc/040074a01bf13001/0/romfs/` trennt Titel-ID und Index. Auch `dlc-updates/` und `system/` können eigene Pakete enthalten.

Wähle den gemeinsamen Elternordner, wenn du Basis, Updates und DLC zusammen packen möchtest. Leere Basispakete werden übersprungen. Updates ohne Basis werden als eigenständig gekennzeichnet. Symbolische Links und Spezialdateien können das Packen verhindern.

## RAW, Zstandard und LZ4B <!-- compression -->

**RAW (unkomprimiert)** speichert die Inhalte ohne Kompression. Eine RAW-NUP ist weiterhin eine einzelne Containerdatei. Für einen Ordner mit den einzelnen Dateien nutze **Entpacken**.

**Zstandard (ZSTD)** bietet Stufen von 1 bis 19. Beginne mit Stufe 3. Höhere Stufen können mehr Rechenzeit und Speicher brauchen. Vergleiche den geschätzten Platzgewinn mit der Dauer eines Testlaufs.

**LZ4B** eignet sich für eine schnelle Blockkompression. ExeFS bleibt dabei unkomprimiert. Der Platzgewinn hängt vom Spiel ab.

### Warum steht dort „Gemischt“?

Die App entscheidet pro Datei, ob sich die Kompression lohnt. Bereits kompakte Inhalte können RAW bleiben. Eine Anzeige wie **Gemischt: RAW + Zstandard** oder **Gemischt: RAW + LZ4B** ist deshalb ein normales Ergebnis.

**Stufe ermitteln** ist für geöffnete NUPs mit Zstandard verfügbar. Die App vergleicht bis zu vier Stichproben mit den Stufen 1 bis 19. **≈ 10** heißt, dass Stufe 10 zu den geprüften Daten passt. Mehrere Treffer oder andere Encoder-Einstellungen können eine eindeutige Schätzung verhindern.

**Größenvorschau** schätzt den Platzbedarf vor dem Packen oder Konvertieren. Sie prüft bei Kompression Stichproben aus bis zu sechs großen Dateien. Gemeinsam genutzte Daten und unterschiedlich gut komprimierbare Inhalte beeinflussen das Endergebnis.

## Einzeln und im Stapel konvertieren <!-- batch -->

### Laufenden Stapel erweitern

Ziehe weitere NUP-Dateien aus dem Finder in den laufenden Stapel. Sie verwenden die gewählte Kompression und werden hinten angestellt. Bei individuellen Zielen wählst du den Speicherort. Später hinzugefügte Originale bleiben auch bei einer früheren Löschbestätigung erhalten.

Unter **Nach diesem Stapel** kannst du für diesen Durchlauf die App beenden oder den Mac in den Ruhezustand versetzen lassen. Standardmäßig passiert nichts. Die Aktion setzt mindestens eine erfolgreiche Konvertierung und einen fehlerfreien Abschluss voraus. Du kannst den Countdown 30 Sekunden lang abbrechen.

### Eine neue NUP erzeugen

Schließe offene Entwürfe ab. Öffne die NUP und wähle **Container → Kompression konvertieren …**. Wähle das Zielformat und einen freien Dateinamen. Die Einzelkonvertierung lässt das Original erhalten.

Der Namensvorschlag ersetzt alte Kompressionskürzel am Ende. Aus `Spiel-RAW-ZSTD.nup` wird beim Wechsel zu LZ4B `Spiel-LZ4B.nup`. Für das erkannte Format zählt der Inhalt der NUP.

### Die ganze Bibliothek auf RAW umstellen

1. Entferne unerwünschte Suchbegriffe und Filter. Klicke auf **Alle auswählen** und kontrolliere die Anzahl.
2. Wähle **Konvertieren … → RAW (unkomprimiert)**. Reine RAW-Dateien bleiben sichtbar und werden übersprungen. Gemischte NUPs werden vollständig in RAW umgewandelt.
3. Wähle **Neben dem Original**, **Gemeinsamer Ordner** oder **Einzeln festlegen**. Prüfe die vorgeschlagenen Pfade. Vorhandene Ziele bleiben erhalten.
4. Starte **Konvertieren**. Die App arbeitet die Liste nacheinander ab und prüft die Inhalte. Kontrolliere abschließend den Status jeder Datei.

### Achtung beim Löschen der Originale

**Originale nach erfolgreicher Prüfung endgültig löschen** ist bei einem neuen Stapel ausgeschaltet. Nach einer Bestätigung für den ganzen Stapel löscht die App jedes Original unmittelbar nach erfolgreichem Speichern und Prüfen der zugehörigen Ausgabe **ohne Papierkorb**. Das gilt auch für größere Ausgaben.

Übersprungene und fehlgeschlagene Dateien behalten ihr Original. Ein Abbruch macht bereits erfolgte Löschungen nicht rückgängig. Lasse die Option aus, wenn du die Ausgaben zuerst selbst vergleichen möchtest.

## Leistung und freier Speicher <!-- performance -->

### Diagramme und NAS-Limit

Die Diagramme zeigen bis zu 60 Sekunden. 100 % CPU entspricht einem ausgelasteten Kern. RAM zeigt den Speicher der App in MiB. Der Durchsatz zeigt die verarbeiteten Daten, ersatzweise die Ein- und Ausgabe der App. Während langer Aufträge kannst du zum **Kompaktfenster** wechseln.

Unter **Einstellungen → Bibliothek und Netzwerk → NAS-Limit** gibst du die gemeinsame Rate für das Lesen und Schreiben der Nutzdaten in MB/s ein. 0 hebt das Limit auf. Die Einstellung gilt ab dem nächsten Auftrag. Die Netzwerkaktivität anderer Apps bleibt unverändert.

Öffne mit **⌘,** die Einstellungen und wähle **Leistung**. Die Einstellungen gelten für den nächsten Auftrag.

**Eco** nutzt höchstens zwei Threads. **Ausgeglichen** nutzt bis zu acht. **Maximale Leistung** kann alle verfügbaren Kerne einsetzen. **Benutzerdefiniert** lässt dich Threads und RAM-Budget selbst wählen.

Das geschätzte Budget für Zstandard-Threads ist auf ein Viertel des physischen Arbeitsspeichers begrenzt. Der übrige Speicherbedarf der App kommt dazu. Im macOS-Stromsparmodus gilt standardmäßig eine Grenze von zwei Threads.

### Warum sind nicht alle Kerne ausgelastet?

Zstandard kann einzelne eingebettete Dateien ab 16 MiB parallel komprimieren, auf Stufe 17 bis 19 ab 32 MiB. Viele kleine Dateien, Lesezeiten auf dem NAS oder die Abschlussprüfung können die Auslastung senken. Der Stapel verarbeitet jeweils eine NUP.

**MB/s** bezieht sich auf die verarbeitete unkomprimierte Datenmenge. Die **Restzeit** wird für die aktuelle NUP und bei mehreren Dateien auch für den Stapel geschätzt. Ein Strich ist zu Beginn einer Phase normal.

### Speicherplatz und Ruhezustand

Vor jeder NUP prüft die App den freien Platz am Ziel. Das Original belegt bis zur fertigen, geprüften Ausgabe weiterhin Platz. Eine RAW-Ausgabe kann deutlich größer werden. Falls ein NAS keine Kapazität meldet, kontrolliere den freien Platz direkt auf dem Laufwerk.

**Automatischen Ruhezustand verhindern** hält den Mac beim Packen, Konvertieren und der zugehörigen Prüfung wach. Der Bildschirm darf ausgehen. Zuklappen des MacBooks oder manuelles Einschalten des Ruhezustands kann den Auftrag unterbrechen.

## Pause, Warteschlange und NAS <!-- resume -->

### Kurz unterbrechen

Mit **Pause** hältst du das Packen oder Konvertieren am nächsten geeigneten Punkt an. Ein laufender Netzwerkzugriff kann das verzögern. **Fortsetzen** arbeitet im selben Auftrag weiter. **⌘.** bricht den Vorgang ab.

### Nach einem Neustart weitermachen

1. Wähle beim Vorbereiten des Stapels **Für später speichern**. Auch beim Start des Stapels merkt sich die App offene Aufgaben lokal.
2. Verbinde die benötigten Laufwerke. Öffne in der Bibliothek **Warteschlange fortsetzen …**. Prüfe die gespeicherten Quellpfade und Ziele, auch wenn du inzwischen eine andere Bibliothek geladen hast.
3. Starte den Stapel erneut. Eine fehlende Ausgabe beginnt von vorn. Eine bereits geschriebene, passende Ausgabe kann nach einem Abbruch der Prüfung erneut geprüft werden. Das Löschen der Originale erfordert eine neue Bestätigung.

**Verwerfen** bei der Warteschlange entfernt die gespeicherte Aufgabenliste. Abgeschlossene Ausgaben bleiben bestehen.

### Aufträge und Verlauf

Über das Kalendersymbol im Konvertierungsfenster kannst du direkt eine Startzeit wählen. Öffne das Listensymbol unten rechts. Mit **Für später speichern** im Konvertierungsfenster bereitest du eine Warteschlange vor. Verschiebe Einträge mit den Pfeilen. **Überspringen** entfernt einen Auftrag und lässt die Quelldatei unangetastet. **Für später pausieren** stellt ihn zurück. Ein laufender Auftrag hält am nächsten sicheren Punkt an und beginnt später gegebenenfalls von vorn. Eine bereits geschriebene Ausgabe bleibt zur Prüfung vorgemerkt. Aktiviere pausierte Aufträge mit dem Wiedergabesymbol.

**Start planen** gilt einmalig für die aktiven Einträge. Der Mac muss wach und das Hauptfenster geöffnet sein. Bei offenen Änderungen oder einem anderen Auftrag wartet der Start. Ist die Zeit bereits verstrichen, beginnt die Arbeit bei der nächsten Gelegenheit. **Jetzt starten**, **Nur Fehler wiederholen** und der Zeitplan behalten alle Originale. Ein manueller Start hebt den Termin auf.

Der **Auftragsverlauf** zeigt Startzeit, Dauer und bei Datenübertragungen den mittleren Durchsatz einschließlich Wartezeit und Prüfdurchläufen. Nach erfolglosen Verbindungsversuchen werden betroffene Aufträge für später gespeichert. Unabhängige Aufgaben laufen weiter.

### Frühere Metadaten wiederherstellen

Öffne **Änderungsverlauf** im Kontextmenü eines Spiels oder im Container. Der Verlauf gilt für diesen Dateipfad ab Version 1.6.2. Er zeigt Bearbeitungen, Reparaturen und erfolgreiche Vollprüfungen. Über **Vorheriges Cover** siehst du eine Vorschau des früheren Bildes, sofern verfügbar.

Mit **Rückgängig machen …** stellst du die zuletzt gesicherten Metadaten aller betroffenen Pakete einschließlich Cover wieder her. Prüfe vor der Bestätigung den Pfad. Die App kontrolliert beim Schreiben erneut die Datei und lehnt veraltete Stände ab. Speichere offene Entwürfe vorher. Änderungen an Spieldaten und Strukturreparaturen lassen sich hier nicht rückgängig machen.

Die App speichert lokal bis zu 1.000 Ereignisse beider Verläufe mit Dateipfaden. Für frühere Metadaten sind bis zu 32 MiB pro Änderung und insgesamt 128 MiB vorgesehen. Ältere Sicherungen werden automatisch entfernt. **Verlauf löschen …** entfernt beide Verläufe einschließlich dieser Sicherungen. NUPs und offene Aufträge bleiben erhalten.

### Verbindung zum NAS verloren

Bei erkannten Verbindungsfehlern wartet die App vor bis zu fünf neuen Versuchen. Binde die Freigabe im Finder unter demselben Pfad wieder ein. Die App speichert keine NAS-Zugangsdaten.

Auf SMB-Laufwerken kann die Ausgabedatei schon während des Schreibens sichtbar sein. Warte auf das Ergebnis der Prüfung, bevor du die Datei öffnest oder verschiebst.

Bei einem regulären Abbruch räumt die App eigene unfertige Ausgaben auf. Nach einem Absturz prüft sie beim nächsten Start, beim Einbinden eines Laufwerks und nach dem Aufwachen vorgemerkte Pfade. Sie entfernt nur eindeutig zuordenbare, unvollständige Ausgaben. Lass die Dateien bis dahin am ursprünglichen Ort.

**Bereinigung ausstehend …** weist auf vorgemerkte Ausgaben hin. Verbinde das Laufwerk und klicke auf den Hinweis, um die Prüfung erneut zu starten. Dieser bestätigte Versuch schließt manuelle Ordner ein.

## Fehler beheben <!-- troubleshooting -->

### „Die Originaldatei wurde inzwischen verändert“

Die geöffnete Fassung oder die Reparaturvorschau passt nicht mehr zum gespeicherten Stand. Beende parallele Schreibvorgänge und warte auf die Synchronisierung. Halte ungespeicherte Eingaben fest, bevor du einen Entwurf verwirfst. Öffne die NUP erneut und erstelle eine frische Vorschau.

### „Nur Lesen“ oder „Metadaten-Protokoll kann nicht veröffentlicht werden“

Prüfe im Finder mit **⌘I** den Schreibschutz der Datei und die Rechte am übergeordneten Ordner. Für die direkte Änderung muss die App auch ein kleines Rücknahmeprotokoll neben der NUP anlegen können. Prüfe freien Platz und NAS-Verbindung. Öffne die Datei nach einer Rechteänderung erneut.

### „NPDM im Dateibaum und Metadaten-TLV widersprechen sich“

Die Programmangaben im Paket und im gespeicherten Metadatenfeld weichen voneinander ab. Prüfe die gemeldeten Pfade und die Quelle des Dumps. Der Dateiname allein belegt keine Titel-ID. Wenn die Feldnummern eines älteren Formats eindeutig zugeordnet werden können, bietet die App eine Metadatenreparatur an.

### „Vorhandene Sprachdaten sind nicht lesbar“

Lass die Sprachliste unverändert, solange du die bisherigen Daten erhalten möchtest. Prüfe zuerst, ob **Metadaten reparieren** eine eindeutige Feldzuordnung vorschlägt. Kontrolliere danach Titel und Icons für jede Sprache.

### Dateifehler oder unterbrochene Reparatur

Bei einem SHA-256- oder Dekompressionsfehler öffne das **Prüfergebnis** und notiere Paket und internen Pfad. Prüfe die Quelle erneut. Eine Metadatenkorrektur kann fehlende Inhalte nicht ersetzen.

Lass nach einer unterbrochenen Reparatur die NUP und ihr Rücknahmeprotokoll im selben Ordner und behalte die Namen bei. Stelle die Verbindung wieder her und öffne die NUP regulär, damit die App den gespeicherten Stand prüfen und gegebenenfalls wiederherstellen kann.

## Tastatur und Darstellung <!-- shortcuts -->

Unter **Einstellungen → Tastaturkurzbefehle** kannst du 14 Befehlen eigene Kombinationen zuweisen. Reservierte und bereits belegte Tasten sind gesperrt. Im Folgenden stehen die Standardbelegungen.

### Finder-Dienste und Aufträge

Markiere eine oder mehrere NUPs im Finder und öffne per Rechtsklick **Dienste**. **NUPs konvertieren …** öffnet die Stapeloptionen. **NUPs vollständig prüfen** prüft alle ausgewählten Dateien erneut. **NUPs entpacken …** fragt nach einem Zielordner und legt je NUP einen neuen Unterordner mit der Endung -Dump an. Bei gleichen Namen wähle getrennte Ziele. Falls ein Dienst fehlt, prüfe die Dienste unter Tastatur → Tastaturkurzbefehle in den macOS-Systemeinstellungen.

Unter **Einstellungen → Aufträge unter macOS** steuerst du die Prozentanzeige im Dock, die optionale Anzeige in der Menüleiste und Mitteilungen. Ein Klick auf die Prozentanzeige in der Menüleiste bringt den Auftrag nach vorn. Für Mitteilungen fragt macOS nach Erlaubnis.

Unter **Updates** kannst du manuell nach neuen Versionen suchen oder die automatische Abfrage einschalten. Die App fragt GitHub bei Aktivierung höchstens einmal täglich ab. Über den Link öffnest du die Release-Seite und entscheidest selbst über Download und Installation.

### Navigieren

**⌘1 · ⌘2 · ⌘3** wechseln zu Container, Bibliothek und Erstellen.

**⌘O** öffnet eine NUP. **⇧⌘O** wählt den Bibliotheksordner. **⌘N** öffnet die Ansicht zum Erstellen.

**⌘F** fokussiert das Suchfeld der aktiven Ansicht. **⌘R** liest die Bibliothek neu ein.

### Bearbeiten und prüfen

**⌘S** übernimmt Änderungen im Original. **⇧⌘S** speichert eine neue NUP.

**⇧⌘D** öffnet die Diagnose. **⇧⌘R** prüft alle Dateien. **⇧⌘E** entpackt die gesamte NUP.

**⌘.** bricht den laufenden Vorgang ab. **⌘W** schließt das aktive Fenster.

### Hilfe und Sprache

**⌘?** öffnet diese Hilfe. Du erreichst sie auch über **Hilfe → NUP Studio-Hilfe**. Das Fragezeichen in der Metadatenprüfung öffnet direkt die Erklärung der Ergebnisse.

**⌘,** öffnet die Einstellungen. Unter **Darstellung** kannst du **Größere Bedienelemente** einschalten. Unter **Sprache der App** wählst du die Systemsprache, Deutsch, Englisch oder Rumänisch. Die Hilfe folgt der App-Sprache und funktioniert offline.
