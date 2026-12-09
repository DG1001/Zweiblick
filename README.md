# MacCommander

Zwei-Panel-Dateimanager für macOS im Stil des Total Commander. Nativ (SwiftUI/AppKit), kein Electron. Benötigt macOS 14+.

## Bauen & Starten
    ./build-app.sh && open MacCommander.app
oder zum Ausprobieren: `swift run`

Beim ersten Zugriff auf Schreibtisch/Dokumente/Downloads fragt macOS nach Erlaubnis.
Für `/Library` etc. unter Systemeinstellungen → Datenschutz → „Vollständiger Festplattenzugriff“ erlauben.

## Tasten
| Taste | Aktion |
|---|---|
| Tab | Panel wechseln |
| ↑ ↓ / Bild / Pos1 / Ende | Cursor |
| Enter / Backspace | Ordner öffnen / eine Ebene hoch |
| Leertaste, ⇧↑↓, ⌘-Klick, ⇧-Klick | markieren (rot; Leertaste auf Ordner berechnet seine Größe) · ⌘A alles |
| ⌘+ / ⌘- / ⇧⌘I / ⌥⌘A | Gruppe markieren / abwählen (z. B. `*.jpg;*.png`) / umkehren / nichts |
| F2 / F3 / F4 | Umbenennen / Übersicht (Quick Look, folgt dem Cursor; Ordner: Größe) / im Texteditor bearbeiten |
| ⇧F4 | neue Textdatei |
| F5 / F6 | Kopieren / Verschieben ins andere Panel |
| ⌥F5 | markierte Einträge als ZIP ins andere Panel packen |
| F7 / F8 (Entf, ⌘⌫) | Ordner anlegen / in den Papierkorb |
| Buchstaben tippen | Schnellsuche |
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
| ⌘J | Befehlszeile (`cd`, beliebige Shell-Befehle im aktiven Ordner) |

Mit gedrückter ⇧- bzw. ⌥-Taste zeigt die F-Tastenleiste die Zweitbelegung.

## Maus
- Klick setzt den Cursor, Doppelklick öffnet, Rechtsklick zeigt ein Kontextmenü (u. a. „Öffnen mit“).
- Die Pfadleiste ist klickbar; Doppelklick oder ⌘L zum Eintippen.
- Dateien zwischen den Panels oder aus dem Finder hineinziehen kopiert sie, mit ⌘ beim Ablegen werden sie verschoben.
- Ordner aktualisieren sich von selbst, wenn sich ihr Inhalt außerhalb der App ändert.

Auf Mac-Tastaturen ggf. `fn` mit F-Taste drücken – oder die Buttons unten bzw. ⌘2…⌘8 (Menü „Befehle“) nutzen.
