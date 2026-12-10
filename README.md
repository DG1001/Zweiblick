# Zweiblick

Zwei-Panel-Dateimanager für macOS, bedient wie der Total Commander: F-Tasten, Tastatur zuerst, zwei Ordner nebeneinander.
Nativ mit SwiftUI und AppKit, kein Electron. Benötigt macOS 14 oder neuer.

*A keyboard-driven two-pane file manager for macOS in the spirit of Total Commander. Native SwiftUI/AppKit. The UI is German.*

![Zweiblick maximiert: links die Dateiliste eines Git-Repositories mit eingefärbter Code-Vorschau darunter, rechts das eingebettete Terminal](docs/screenshot.jpg)

**Was drin ist:** Tabs je Panel · Suche nach Name und Inhalt · Mehrfach-Umbenennen · Ordnervergleich ·
Archive (zip, tar, 7z) wie Ordner öffnen · Quick Look und Vorschau im anderen Panel oder unter der Liste (Markdown formatiert, Syntax-Highlighting, Git-Diff) ·
eingebettetes Terminal (htop, btop, Claude Code …) · SFTP über das System-ssh · Git-Status · Finder-Tags ·
Prüfsummen · Schnellfilter · Widerrufen · Ziehen und Ablegen mit dem Finder.

## Bauen & Starten
    ./build-app.sh && open Zweiblick.app
oder zum Ausprobieren: `swift run`. Tests: `swift test`
(den SFTP-Test gegen einen lokalen Test-sshd aktiviert die Umgebungsvariable `MC_SSHD_DIR`, siehe `Tests/ZweiblickTests/FeatureTests.swift`).

Beim ersten Zugriff auf Schreibtisch/Dokumente/Downloads fragt macOS nach Erlaubnis.
Für `/Library` etc. unter Systemeinstellungen → Datenschutz → „Vollständiger Festplattenzugriff“ erlauben.

## Tasten
| Taste | Aktion |
|---|---|
| Tab | Panel wechseln – bei eingeblendetem Terminal ins Terminal springen (zurück mit ⌥⌘J) |
| ↑ ↓ / Bild / Pos1 / Ende | Cursor |
| Enter / Backspace | Ordner öffnen / eine Ebene hoch |
| Leertaste, ⇧↑↓, ⌘-Klick, ⇧-Klick | markieren (rot; Leertaste auf Ordner berechnet seine Größe) · ⌘A alles |
| ⌘+ / ⌘- / ⇧⌘I / ⌥⌘A | Gruppe markieren / abwählen (z. B. `*.jpg;*.png`) / umkehren / nichts |
| F2 / F3 / F4 | Umbenennen / Übersicht (Quick Look, folgt dem Cursor; Ordner: Größe) / im Texteditor bearbeiten |
| ⇧F4 | neue Textdatei |
| F5 / F6 | Kopieren / Verschieben ins andere Panel |
| ⌥F5 | markierte Einträge als ZIP ins andere Panel packen |
| F7 / F8 (Entf, ⌘⌫) | Ordner anlegen / in den Papierkorb |
| ⌘Z | letzte Dateiaktion widerrufen (Umbenennen, Kopieren, Verschieben, Papierkorb, Anlegen, Packen) |
| Buchstaben tippen | Schnellsuche (springt zum ersten passenden Namen) |
| ⌃S | Schnellfilter: Tippen blendet alles andere aus, ⌫ löscht, Esc beendet |
| ⌃Q | Vorschau im anderen Panel: Quelltext mit Syntax-Highlighting, Markdown formatiert, sonst Quick Look; Ordner mit Kennzahlen (siehe unten) |
| ⌃⇧Q | Vorschau unter der Dateiliste – mit Terminal daneben hast du Liste, Vorschau und Terminal zugleich |
| ⌥⌘J | Terminal im anderen Panel einblenden – danach springt ⌥⌘J zwischen Terminal und Panels |
| ⌥⌘⇧J | Terminal über die volle Fensterbreite (z. B. für btop oder Claude Code) |
| ⌃1 … ⌃7 / ⌃0 | Finder-Tag Rot … Grau umschalten / alle entfernen |
| ⌥⌘+ / ⌥⌘- / ⌥⌘0 | Schrift größer / kleiner / normal |
| Darstellung › Erscheinungsbild | Wie System, Hell oder Dunkel – gilt für Listen, Vorschau und Terminal |
| ⌘← / ⌘→ | anderes Panel auf diesen Ordner setzen |
| ⌘U | Panels tauschen |
| ⌘[ / ⌘] | zurück / vorwärts (Verlauf je Tab) |
| ⌘L | Pfad eintippen (auch Dateipfade: Ordner öffnen, Datei auswählen) |
| ⌘D | aktuellen Ordner zu den Favoriten (★ über jedem Panel) |
| ⌥⌘C / ⌥⌘R / ⌥⌘T | Pfad kopieren / im Finder zeigen / Terminal hier öffnen |
| ⌘⇧. | versteckte Dateien |
| ⌘T / ⌘W | neuer Tab / Tab schließen (je Panel) |
| ⌃Tab / ⌃⇧Tab | nächster / voriger Tab |
| ⌥F7 oder ⌘F | Suchen (Name mit `*` `?`, mehrere mit `;`, optional Inhalt) |
| ⌃M | Mehrfach umbenennen (`[N]` Name, `[E]` Erweiterung, `[C]` Zähler, Suchen/Ersetzen) |
| ⇧F2 | Ordner vergleichen und Unterschiede markieren |
| Enter auf zip, tar(.gz/.bz2/.xz), 7z, jar | Archiv wie einen Ordner öffnen (nur lesen; F5 kopiert heraus) |
| ⌘K | mit SFTP-Server verbinden |
| ⌘J | Befehlszeile (`cd`, beliebige Shell-Befehle im aktiven Ordner; auf Servern per ssh) |

Mit gedrückter ⇧- bzw. ⌥-Taste zeigt die F-Tastenleiste die Zweitbelegung.

## Maus
- Klick setzt den Cursor, Doppelklick öffnet, Rechtsklick zeigt ein Kontextmenü (u. a. „Öffnen mit“).
- Die Pfadleiste ist klickbar; Doppelklick oder ⌘L zum Eintippen.
- Dateien zwischen den Panels oder aus dem Finder hineinziehen kopiert sie, mit ⌘ beim Ablegen werden sie verschoben.
- Ordner aktualisieren sich von selbst, wenn sich ihr Inhalt außerhalb der App ändert.
- Rechtsklick auf die Spaltenköpfe wählt Spalten (Typ, Größe, Geändert, Erstellt, Rechte, Git); die Ränder lassen sich ziehen.

## Code-Vorschau
Quelltext zeigt die Vorschau mit Syntax-Highlighting und Zeilennummern – über [highlight.js](https://highlightjs.org)
für über 60 Sprachen (Swift, Python, JS/TS, Go, Rust, C/C++, Shell, JSON, YAML, TOML, SQL, Dockerfile, Verilog …),
hell und dunkel, in der Schriftgröße der Liste. Auch Codeblöcke in formatiertem Markdown werden eingefärbt.
Dateien über 1 MB und unbekannte Formate zeigt weiter Quick Look. In der Seite laufen nur die mitgelieferten Skripte;
Netzzugriffe sperrt eine Content-Security-Policy.

![Dunkles Erscheinungsbild: links die Dateiliste, rechts die Vorschau einer Swift-Datei mit Syntax-Highlighting](docs/screenshot-dark.jpg)

## Ordner-Vorschau
Steht der Cursor auf einem Ordner, zeigt die Vorschau Anzahl Dateien und Unterordner, die Größe (im Hintergrund gezählt,
nach 2,5 s angehalten – „Weiterzählen“ zählt zu Ende) und die zuletzt geänderte Datei. Darunter, je nach Ordner:
**README** (formatiert), **Inhalt** (Platz nach Dateityp, die fünf größten Dateien, Inhaltsliste), **Bilder** (Vorschaubilder),
**Git** (Branch und letzte Commits) und bei Apps **App** (Version, Kennung, Architektur, Signatur).
Ein Klick auf eine Datei springt im Panel dorthin. Pakete wie Apps zählen als Einheit, versteckte Pfade wie `.git` nur zur Größe.
Alle Platzangaben zählen den belegten Platz wie Finder und `du`. Sparse-Dateien wie `Docker.raw` oder VM-Images
und iCloud-Platzhalter sind logisch oft viel größer – die Vorschau nennt diesen nicht belegten Anteil dann extra.

## Vorschau unter der Liste
⌃⇧Q teilt jedes sichtbare Dateipanel: oben die Liste, unten die Vorschau der Datei unter dem Cursor.
Zusammen mit dem Terminal (⌥⌘J) im anderen Panel passt so alles in ein maximiertes Fenster – etwa ein Coding-Agent rechts,
links Liste und Vorschau, um seine Änderungen gleich anzusehen. Die Trennlinie lässt sich ziehen (Doppelklick setzt sie zurück),
die Tastatur bleibt bei der Liste. Ist das Fenster zu niedrig, bleibt nur die Liste.

![Links der Git-Diff einer geänderten Datei, rechts die Ordner-Vorschau mit Größe und Platz nach Dateityp](docs/screenshot-diff.jpg)

## Terminal
⌥⌘J blendet im inaktiven Panel ein echtes Terminal ein (SwiftTerm, xterm-256color, Truecolor, Maus):
deine Login-Shell im Ordner des aktiven Panels – bzw. eine ssh-Sitzung, wenn das Panel einen Server zeigt.
Dort laufen auch htop, btop, vim, opencode oder Claude Code. Ausgeblendet läuft alles weiter.
Solange das Terminal den Fokus hat, gehören ihm alle Tasten (auch Tab, F-Tasten und ⌃-Kombinationen);
⌘-Kürzel bleiben bei Zweiblick. In der Kopfzeile: **cd** schickt das Terminal in den Panel-Ordner
(nur am Prompt, nie in ein laufendes Programm), **Panel** setzt das aktive Panel auf den Ordner des Terminals.

## Git
In Git-Repositories färben sich geänderte (orange), neue (grün), unversionierte (türkis) und Konflikt-Dateien (rot);
Ordner zeigen den wichtigsten Zustand darin. Die Fußzeile nennt Branch, ↑/↓ gegenüber dem Upstream und die Anzahl Änderungen.
Hat eine Datei nicht committete Änderungen, zeigt die Vorschau wahlweise den **Diff** gegenüber HEAD
(Index und Arbeitskopie zusammen, mit Zeilennummern) – umschalten oben rechts zwischen Inhalt und Diff.
Braucht die Xcode-Befehlszeilenwerkzeuge (sonst bleibt die Anzeige aus).

## SFTP
⌘K oder das Netzwerksymbol öffnet die Verbindung. Angemeldet wird über das System-`ssh`: Einträge aus `~/.ssh/config`,
Schlüssel, `ssh-agent` und `known_hosts` gelten wie im Terminal. Passwörter und Hostschlüssel-Rückfragen erscheinen als Dialog;
Zweiblick speichert keine Passwörter. Eine Verbindung bleibt 10 Minuten nach der letzten Aktion offen (ssh ControlMaster).

Auf dem Server gehen: Blättern, F5 herunter- bzw. hochladen (auch per Ziehen ins Panel), F6, F2, F7, F8 (endgültig – Server haben keinen Papierkorb),
F3 Übersicht, F4 bzw. Enter öffnen eine lokale Kopie (Änderungen werden nicht zurückgeladen), Befehlszeile per ssh, ⌥⌘T öffnet ein Terminal mit ssh-Sitzung.
Nicht auf Servern: Suchen, Vergleichen, Mehrfach-Umbenennen, Packen, Tags, Prüfsummen, ⌘Z.
Der Auswerfen-Knopf neben dem Servernamen trennt die Verbindung.

Auf Mac-Tastaturen ggf. `fn` mit F-Taste drücken – oder die Buttons unten bzw. ⌘2…⌘8 (Menü „Befehle“) nutzen.

## Lizenz
MIT – siehe [LICENSE](LICENSE). Das eingebettete Terminal nutzt [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT),
die Code-Vorschau [highlight.js](https://github.com/highlightjs/highlight.js) 11.12.0 (BSD-3-Clause, Lizenz in `Sources/Zweiblick/Resources/hljs/LICENSE`).
„Total Commander“ ist eine Marke von Christian Ghisler; Zweiblick ist ein unabhängiges Projekt.
