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
| Leertaste, ⇧↑↓, ⌘-Klick | markieren (rot) · ⌘A alles |
| F2 / F3 / F4 | Umbenennen / Ansehen (Quick Look, Ordner: Größe) / Bearbeiten |
| F5 / F6 | Kopieren / Verschieben ins andere Panel |
| F7 / F8 (Entf, ⌘⌫) | Ordner anlegen / in den Papierkorb |
| Buchstaben tippen | Schnellsuche |
| ⌘← / ⌘→ | anderes Panel auf diesen Ordner setzen |
| ⌘⇧. | versteckte Dateien |
| ⌘J | Befehlszeile (`cd`, beliebige Shell-Befehle im aktiven Ordner) |

Auf Mac-Tastaturen ggf. `fn` mit F-Taste drücken – oder die Buttons unten bzw. ⌘2…⌘8 (Menü „Befehle“) nutzen.
