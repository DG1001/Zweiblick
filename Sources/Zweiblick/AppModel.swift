import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers

struct AppError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Ein Schritt, der sich mit ⌘Z umkehren lässt
enum UndoStep {
    case moved(from: URL, to: URL)
    case created(URL)
    case trashed(original: URL, trash: URL)
    case renamed([RenameEntry])        // Umkehrplan für Mehrfach-Umbenennen
}

struct UndoRecord {
    let title: String
    let steps: [UndoStep]
}

@MainActor
final class AppModel: ObservableObject {
    let panes: [Pane]
    @Published var active = 0
    @Published var status = ""
    @Published var output = ""
    @Published var showOutput = false
    @Published var command = ""
    @Published var focusCommand = false
    @Published var tool: Tool?
    @Published var volumes: [(name: String, url: URL)] = []
    /// Gedrückte Umschalt-/Wahltaste – die F-Tastenleiste zeigt dann die Zweitbelegung
    @Published var mods: NSEvent.ModifierFlags = []
    @Published var favorites: [URL] = []
    @Published private(set) var transferring = false
    /// Was das inaktive Panel statt der Dateiliste zeigt: Vorschau (⌃Q) oder Terminal (⌥⌘J)
    enum SideMode { case preview, terminal }
    @Published var side: SideMode?
    /// Terminal über die ganze Fensterbreite (für btop, Claude Code & Co.)
    @Published var terminalWide = false
    var quickView: Bool {
        get { side == .preview }
        set { side = newValue ? .preview : (side == .preview ? nil : side) }
    }
    /// Erscheinungsbild: wie macOS, immer hell oder immer dunkel
    enum Theme: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "Wie System"
            case .light: "Hell"
            case .dark: "Dunkel"
            }
        }
        var appearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }
    @Published var theme: Theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .system {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme"); applyTheme() }
    }
    private var appearanceObservation: NSKeyValueObservation?

    /// Vorschau unter der Dateiliste (⌃⇧Q): oben die Liste, unten die Datei unter dem Cursor
    @Published var previewBelow = UserDefaults.standard.bool(forKey: "previewBelow") {
        didSet { UserDefaults.standard.set(previewBelow, forKey: "previewBelow") }
    }
    /// Anteil der Liste an der Panelhöhe, wenn die Vorschau darunter steht
    @Published var previewSplit: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "previewSplit")
        return v > 0 ? v : 0.55
    }() { didSet { UserDefaults.standard.set(Double(previewSplit), forKey: "previewSplit") } }
    /// Das eingebettete Terminal entsteht erst beim ersten Öffnen und läuft dann weiter
    private(set) var terminalSession: TerminalSession?
    var terminal: TerminalSession {
        if let t = terminalSession { return t }
        let t = TerminalSession()
        t.applyStyle(fontSize: fontSize)
        terminalSession = t
        return t
    }
    @Published private(set) var undoStack: [UndoRecord] = []
    @Published var recentHosts: [RemoteHost] = []

    // Spalten & Schrift
    @Published var columns: [Column] = Column.defaults { didSet { saveLayout() } }
    @Published var widths: [Column: CGFloat] = [:] { didSet { saveLayout() } }
    @Published var fontSize: CGFloat = 12 { didSet { saveLayout(); terminalSession?.applyStyle(fontSize: fontSize) } }

    private(set) var renameSources: [URL] = []
    private(set) var checksumSources: [URL] = []

    private var monitors: [Any] = []
    private var cancelRequested = false
    private var lastPattern = "*"
    private var bag: Set<AnyCancellable> = []
    private let fm = FileManager.default

    var cur: Pane { panes[active] }
    var other: Pane { panes[1 - active] }

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func start(_ i: Int, _ fallback: URL) -> URL {
            if let p = UserDefaults.standard.string(forKey: "pane\(i)"),
               FileManager.default.fileExists(atPath: p) { return URL(fileURLWithPath: p) }
            return fallback
        }
        panes = [Pane(index: 0, url: start(0, home)),
                 Pane(index: 1, url: start(1, home.appendingPathComponent("Downloads")))]
        for pane in panes {
            let paths = UserDefaults.standard.stringArray(forKey: "tabs\(pane.index)") ?? []
            pane.restoreTabs(paths.map { URL(fileURLWithPath: $0) },
                             index: UserDefaults.standard.integer(forKey: "tab\(pane.index)"))
        }
        let d = UserDefaults.standard
        favorites = (d.stringArray(forKey: "favorites") ?? []).map { URL(fileURLWithPath: $0) }
        if let data = d.data(forKey: "recentHosts"), let hosts = try? JSONDecoder().decode([RemoteHost].self, from: data) {
            recentHosts = hosts
        }
        if let cols = d.stringArray(forKey: "columns") { columns = cols.compactMap(Column.init(rawValue:)) }
        if let w = d.dictionary(forKey: "columnWidths") as? [String: Double] {
            widths = Dictionary(uniqueKeysWithValues: w.compactMap { k, v in Column(rawValue: k).map { ($0, CGFloat(v)) } })
        }
        if d.double(forKey: "fontSize") > 0 { fontSize = d.double(forKey: "fontSize") }

        // Fenstertitel, Werkzeugleiste und Befehlszeile hängen vom Ordner des aktiven Panels ab
        for p in panes {
            Publishers.MergeMany(p.$url.map { _ in () }.eraseToAnyPublisher(),
                                 p.$back.map { _ in () }.eraseToAnyPublisher(),
                                 p.$forward.map { _ in () }.eraseToAnyPublisher(),
                                 p.$showHidden.map { _ in () }.eraseToAnyPublisher(),
                                 p.$remote.map { _ in () }.eraseToAnyPublisher())
                .sink { [weak self] in self?.objectWillChange.send() }
                .store(in: &bag)
        }
        refreshVolumes()
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAll(includeRemote: false); self?.refreshVolumes() }
        }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.mods = [] }
        }
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVolumes() }
            }
        }
    }

    func refreshVolumes() {
        let urls = fm.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey],
                                        options: [.skipHiddenVolumes]) ?? []
        volumes = urls.map { u in
            let n = (try? u.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? u.lastPathComponent
            return (n, u)
        }
    }

    func reloadAll(includeRemote: Bool = true) {
        panes.filter { includeRemote || !$0.isRemote }.forEach { $0.reload() }
    }

    func go(_ pane: Pane, to path: String) {
        if let r = pane.remote {
            let p = path.hasPrefix("/") ? path : SFTPConnection.join(pane.url.path, path)
            pane.navigate(to: r.url((p as NSString).standardizingPath))
            NSApp.keyWindow?.makeFirstResponder(nil)
            return
        }
        let expanded = (path as NSString).expandingTildeInPath
        let u = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded)
            : pane.url.appendingPathComponent(expanded)
        if !pane.navigate(to: u) {
            // Datei angegeben: Ordner öffnen und Datei auswählen
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue {
                pane.navigate(to: u.deletingLastPathComponent(), select: u.lastPathComponent)
            } else {
                status = "Ordner nicht gefunden: \(path)"; NSSound.beep()
            }
        }
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    func toggleHidden() {
        let v = !cur.showHidden
        panes.forEach { $0.showHidden = v; $0.reload() }
    }

    func toggleQuickView() {
        quickView.toggle()
        status = quickView ? "Vorschau im anderen Panel – ⌃Q schließt sie" : ""
    }

    func applyTheme() {
        NSApp.appearance = theme.appearance
    }

    /// Wechselt das Erscheinungsbild (eigene Wahl oder macOS), bekommt das Terminal passende Grundfarben
    private func observeAppearance() {
        guard appearanceObservation == nil else { return }
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let t = self.terminalSession else { return }
                    t.applyStyle(fontSize: self.fontSize)
                }
            }
        }
    }

    func togglePreviewBelow() {
        previewBelow.toggle()
        status = previewBelow ? "Vorschau unter der Liste – ⌃⇧Q blendet sie aus" : ""
    }

    // MARK: Terminal

    /// ⌥⌘J: einblenden – dann zwischen Terminal und Panels hin- und herspringen
    func toggleTerminal() {
        if side != .terminal {
            side = .terminal
            status = "Terminal – ⌥⌘J springt zwischen Terminal und Panels"
            DispatchQueue.main.async { self.terminal.focus() }
        } else if terminal.hasFocus {
            terminal.unfocus()
            status = "Panels – ⌥⌘J oder Tab springt ins Terminal"
        } else {
            terminal.focus()
        }
    }

    func hideTerminal() {
        guard side == .terminal else { return }
        terminalSession?.unfocus()
        side = nil
    }

    /// Terminal wechselt in den Ordner des aktiven Panels
    func terminalFollowPanel() {
        guard !cur.isRemote else { return }
        if terminal.cd(cur.url.resolvingSymlinksInPath()) { terminal.focus() }
        else { status = "Im Terminal läuft gerade ein Programm – cd geht nur am Prompt"; NSSound.beep() }
    }

    /// Aktives Panel wechselt in den Ordner des Terminals
    func panelFollowTerminal() {
        guard let d = terminal.shellDirectory else { status = "Ordner des Terminals nicht ermittelbar"; NSSound.beep(); return }
        cur.navigate(to: d)
    }

    // MARK: Spalten & Schrift

    func width(_ c: Column) -> CGFloat { widths[c] ?? c.defaultWidth }
    func setWidth(_ c: Column, _ w: CGFloat) { widths[c] = min(max(w, 28), 400) }
    func toggleColumn(_ c: Column) {
        if let i = columns.firstIndex(of: c) { columns.remove(at: i) }
        else { columns = Column.allCases.filter { columns.contains($0) || $0 == c } }
    }
    func resetColumns() { columns = Column.defaults; widths = [:] }
    func changeFont(_ delta: CGFloat) { fontSize = delta == 0 ? 12 : min(max(fontSize + delta, 10), 20) }

    private func saveLayout() {
        let d = UserDefaults.standard
        d.set(columns.map(\.rawValue), forKey: "columns")
        d.set(Dictionary(uniqueKeysWithValues: widths.map { ($0.key.rawValue, Double($0.value)) }), forKey: "columnWidths")
        d.set(Double(fontSize), forKey: "fontSize")
    }

    // MARK: Tastatur (Total-Commander-artig)

    func installKeyMonitor() {
        guard monitors.isEmpty else { return }
        applyTheme()
        observeAppearance()
        DragOut.shared.install()
        let previewTarget: () -> URL? = { [weak self] in
            guard let c = self?.cur.current, !c.isParent, c.url.isFileURL else { return nil }
            return c.url
        }
        QuickLook.shared.keyHandler = { [weak self] e in
            guard let self else { return false }
            let h = self.handleKey(e)
            QuickLook.shared.follow(previewTarget())
            return h
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard let self else { return e }
            let handled = MainActor.assumeIsolated { () -> Bool in
                // Hat das Terminal den Fokus, gehören ihm die Tasten. ⌃-Kombinationen gehen direkt hin,
                // sonst würden Menükürzel wie ⌃Q oder ⌃M sie abfangen (htop, nano, Claude Code brauchen sie).
                if self.side == .terminal, let t = self.terminalSession, t.hasFocus {
                    if e.modifierFlags.intersection([.control, .command]) == .control {
                        t.view.keyDown(with: e)
                        return true
                    }
                    return false
                }
                let h = self.handleKey(e)
                QuickLook.shared.follow(previewTarget())
                return h
            }
            return handled ? nil : e
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] e in
            MainActor.assumeIsolated {
                let m = e.modifierFlags.intersection([.shift, .option])
                if self?.mods != m { self?.mods = m }
            }
            return e
        }) { monitors.append(m) }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard NSApp.modalWindow == nil, tool == nil, let window = e.window,
              window.sheetParent == nil, window.attachedSheet == nil else { return false }
        if window.firstResponder is NSText { return false }   // Eingabefeld hat Vorrang
        let f = e.modifierFlags.intersection([.shift, .control, .option, .command])
        let cmd = f.contains(.command), shift = f.contains(.shift), ctrl = f.contains(.control)
        let plain = f.isEmpty
        let ql = QuickLook.shared.isVisible

        // Schnellfilter: Tippen filtert, ⌫ löscht, Esc beendet
        if let text = cur.filter {
            switch e.keyCode {
            case 53: cur.filter = nil; return true
            case 51 where plain: cur.filter = text.isEmpty ? nil : String(text.dropLast()); return true
            default:
                if plain || shift, let ch = e.characters, ch.unicodeScalars.count == 1, let sc = ch.unicodeScalars.first,
                   sc.value >= 33, sc.value != 127, !(0xF700...0xF8FF).contains(sc.value) {
                    cur.filter = text + ch; return true
                }
            }
        }

        switch e.keyCode {
        case 53 where ql, 49 where ql && plain, 99 where ql && plain:   // Esc/Leertaste/F3 schließt Übersicht
            QuickLook.shared.close(); return true
        case 1 where f == .control: cur.filter = cur.filter == nil ? "" : nil; return true   // ⌃S Schnellfilter
        case 12 where f == .control: toggleQuickView(); return true    // ⌃Q Vorschau
        case 12 where f == [.control, .shift]: togglePreviewBelow(); return true  // ⌃⇧Q Vorschau unten
        case 48 where ctrl: cur.cycleTab(shift ? -1 : 1); return true  // ⌃Tab
        case 17 where f == .command: cur.newTab(); return true         // ⌘T
        case 13 where f == .command && cur.tabs.count > 1: cur.closeTab(cur.tabIndex); return true  // ⌘W
        case 98 where f == .option: openSearch(); return true          // ⌥F7
        case 3 where f == .command: openSearch(); return true          // ⌘F
        case 46 where f == .control: openRename(); return true         // ⌃M
        case 120 where f == .shift: openCompare(); return true         // ⇧F2
        case 118 where f == .shift: newFile(); return true             // ⇧F4
        case 96 where f == .option: pack(); return true                // ⌥F5
        case 48 where plain:                                           // Tab: Panel wechseln
            // Neben dem Terminal: hineinspringen statt Liste und Terminal die Seiten tauschen zu lassen
            if side == .terminal { terminal.focus(); status = "Terminal – ⌥⌘J springt zurück zur Liste" }
            else { active = 1 - active }
            return true
        case 126 where plain || shift: cur.move(-1, extendMark: shift); return true
        case 125 where plain || shift: cur.move(1, extendMark: shift); return true
        case 126 where cmd: cur.goUp(); return true
        case 125 where cmd: cur.open(); return true
        case 116 where plain: cur.move(-20); return true               // Bild ↑
        case 121 where plain: cur.move(20); return true                // Bild ↓
        case 115 where plain: cur.cursor = 0; return true              // Pos1
        case 119 where plain: cur.cursor = max(cur.items.count - 1, 0); return true
        case 36 where plain, 76 where plain: cur.open(); return true   // Enter
        case 51 where plain: cur.goUp(); return true                   // Backspace
        case 51 where cmd, 117 where plain: trash(); return true       // ⌘⌫ / Entf
        case 49 where plain:                                           // Leertaste: markieren (+ Ordnergröße)
            if let c = cur.current {
                if c.isDir { cur.computeSize(c) }
                cur.toggleMark(c)
            }
            cur.move(1); return true
        case 0 where f == .command: cur.markAll(); return true         // ⌘A
        case 15 where f == .command: reloadAll(); return true          // ⌘R
        case 47 where cmd && shift: toggleHidden(); return true        // ⌘⇧.
        case 123 where f == .command, 124 where f == .command:         // ⌘← / ⌘→ Ziel = dieser Ordner
            other.navigate(to: cur.url); return true
        case 120 where plain: rename(); return true                    // F2
        case 99 where plain: view(); return true                       // F3
        case 118 where plain: edit(); return true                      // F4
        case 96 where plain: transfer(move: false); return true        // F5
        case 97 where plain: transfer(move: true); return true         // F6
        case 98 where plain: makeFolder(); return true                 // F7
        case 100 where plain: trash(); return true                     // F8
        default: break
        }
        if (plain || shift), let ch = e.characters, ch.unicodeScalars.count == 1,
           let sc = ch.unicodeScalars.first,
           CharacterSet.alphanumerics.contains(sc) || "._-".unicodeScalars.contains(sc) {
            cur.quickSearch(ch); return true
        }
        return false
    }

    // MARK: Werkzeuge

    func openSearch() { if tool == nil, localOnly(cur, "Suchen") { tool = .search } }
    func openCompare() {
        if tool == nil, localOnly(panes[0], "Vergleichen"), localOnly(panes[1], "Vergleichen") { tool = .compare }
    }
    func openRename() {
        guard tool == nil, localOnly(cur, "Mehrfach umbenennen"), writable(cur) else { return }
        renameSources = cur.targets()
        if !renameSources.isEmpty { tool = .rename }
    }
    func openChecksum() {
        guard tool == nil, localOnly(cur, "Prüfsummen") else { return }
        checksumSources = cur.targetItems().filter { !$0.isDir }.map(\.url)
        if checksumSources.isEmpty { status = "Prüfsummen gibt es nur für Dateien"; NSSound.beep() }
        else { tool = .checksum }
    }
    func openConnect() { if tool == nil { tool = .connect } }

    func reveal(_ url: URL) {
        tool = nil
        if url.lastPathComponent.hasPrefix(".") && !cur.showHidden { cur.showHidden = true }
        cur.navigate(to: url.deletingLastPathComponent(), select: url.lastPathComponent)
        cur.reload(select: url.lastPathComponent)
    }

    func applyRename(_ urls: [URL], rules: RenameRules) {
        let plan = MultiRename.plan(urls, rules: rules)   // unmittelbar vor dem Ausführen neu prüfen
        tool = nil
        guard !plan.contains(where: { $0.problem != nil }) else {
            return Dialogs.error("Umbenennen nicht möglich", "Der Ordnerinhalt hat sich geändert.")
        }
        do {
            try MultiRename.apply(plan)
            let changed = plan.filter(\.changed)
            record("Mehrfach umbenennen", [.renamed(changed.map {
                RenameEntry(url: $0.url.deletingLastPathComponent().appendingPathComponent($0.newName),
                            newName: $0.url.lastPathComponent)
            })])
            status = "\(changed.count) Objekte umbenannt"
        } catch { Dialogs.error("Umbenennen fehlgeschlagen", error.localizedDescription) }
        cur.marked = []
        reloadAll()
    }

    func mark(_ diffs: [DirDiff]) {
        tool = nil
        for pane in panes {
            let names = Compare.marks(diffs, left: pane.index == 0)
            pane.marked = Set(pane.items.filter { !$0.isParent && names.contains($0.name) }.map(\.url))
        }
        status = "\(diffs.count) Unterschiede"
    }

    /// Archive sind nur lesbar
    private func writable(_ pane: Pane) -> Bool {
        if !pane.isArchive { return true }
        status = "Archive sind nur lesbar – Dateien lassen sich mit F5 herauskopieren."
        NSSound.beep()
        return false
    }

    /// Funktionen, die es auf Servern nicht gibt
    private func localOnly(_ pane: Pane, _ what: String) -> Bool {
        if !pane.isRemote { return true }
        status = "\(what) ist auf Servern nicht verfügbar"
        NSSound.beep()
        return false
    }

    // MARK: Rückgängig

    func record(_ title: String, _ steps: [UndoStep]) {
        guard !steps.isEmpty else { return }
        undoStack.append(UndoRecord(title: title, steps: steps))
        if undoStack.count > 30 { undoStack.removeFirst() }
    }

    var undoTitle: String? { undoStack.last?.title }

    /// ⌘Z: in Eingabefeldern Text-Rückgängig, sonst die letzte Dateiaktion
    func undoOrText() {
        if terminalSession?.hasFocus == true { return }   // ⌘Z im Terminal widerruft keine Dateiaktion
        if NSApp.keyWindow?.firstResponder is NSText {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        } else { undo() }
    }

    func undo() {
        guard tool == nil, !transferring else { return }
        guard let r = undoStack.popLast() else { status = "Nichts zum Rückgängigmachen"; NSSound.beep(); return }
        var errs: [String] = []
        for step in r.steps.reversed() {
            do {
                switch step {
                case .moved(let from, let to):
                    guard !fm.fileExists(atPath: from.path) else {
                        throw AppError(message: "„\(from.lastPathComponent)“ existiert dort schon wieder")
                    }
                    try fm.moveItem(at: to, to: from)
                case .created(let u):
                    if fm.fileExists(atPath: u.path) { try fm.trashItem(at: u, resultingItemURL: nil) }
                case .trashed(let original, let trash):
                    guard !fm.fileExists(atPath: original.path) else {
                        throw AppError(message: "„\(original.lastPathComponent)“ existiert schon wieder")
                    }
                    try fm.moveItem(at: trash, to: original)
                case .renamed(let plan):
                    try MultiRename.apply(plan)
                }
            } catch { errs.append(error.localizedDescription) }
        }
        reloadAll()
        status = errs.isEmpty ? "„\(r.title)“ rückgängig gemacht" : "Rückgängig nur teilweise möglich"
        if !errs.isEmpty { Dialogs.error("Rückgängig nur teilweise möglich", errs.joined(separator: "\n")) }
    }

    // MARK: Markieren & Tags

    func selectPattern(select: Bool) {
        guard tool == nil, let p = Dialogs.prompt(select ? "Gruppe markieren" : "Gruppe abwählen",
                                                  "Platzhalter * und ?, mehrere Muster mit ; trennen",
                                                  initial: lastPattern, ok: select ? "Markieren" : "Abwählen")
        else { return }
        lastPattern = p
        cur.selectPattern(p, select: select)
    }

    /// Finder-Tag umschalten: haben alle Ziele ihn schon, wird er entfernt, sonst gesetzt
    func toggleTag(_ labelIndex: Int) {
        guard tool == nil, localOnly(cur, "Tags"), writable(cur) else { return }
        let items = cur.targetItems()
        guard !items.isEmpty, Tags.names.indices.contains(labelIndex) else { return }
        let name = Tags.names[labelIndex]
        let remove = items.allSatisfy { $0.tags.contains(name) }
        var errs: [String] = []
        for i in items {
            var t = i.tags
            if remove { t.removeAll { $0 == name } } else if !t.contains(name) { t.append(name) }
            do { try Tags.set(t, on: i.url) } catch { errs.append("\(i.name): \(error.localizedDescription)") }
        }
        cur.reload()
        status = remove ? "Tag „\(name)“ entfernt" : "Tag „\(name)“ gesetzt"
        if !errs.isEmpty { Dialogs.error("Tags nicht gesetzt", errs.joined(separator: "\n")) }
    }

    func clearTags() {
        guard tool == nil, localOnly(cur, "Tags"), writable(cur) else { return }
        for i in cur.targetItems() { try? Tags.set([], on: i.url) }
        cur.reload()
        status = "Tags entfernt"
    }

    // MARK: Panels & Orte

    func swapPanels() {
        let (a, b) = (panes[0].url, panes[1].url)
        panes[0].navigate(to: b)
        panes[1].navigate(to: a)
    }

    private func displayPath(_ u: URL, in pane: Pane) -> String {
        if let r = pane.remote { return "\(r.host.title):\(u.path)" }
        return ArchiveStore.shared.displayPath(u)
    }

    func copyPaths() {
        let paths = cur.targets().map { displayPath($0, in: cur) }
        let text = paths.isEmpty ? cur.displayPath : paths.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status = paths.count > 1 ? "\(paths.count) Pfade kopiert" : "Pfad kopiert: \(text)"
    }

    func revealInFinder() {
        guard localOnly(cur, "Im Finder zeigen") else { return }
        let t = cur.targets()
        if t.isEmpty { NSWorkspace.shared.open(cur.url) }
        else { NSWorkspace.shared.activateFileViewerSelecting(t) }
    }

    func openTerminal() {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        if let r = cur.remote {
            // Kleines .command-Skript: Terminal öffnet eine ssh-Sitzung im aktuellen Serverordner
            let script = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mc-ssh-\(UUID().uuidString).command")
            let cmd = r.sshCommand(cd: cur.url.path)
            try? "#!/bin/sh\nrm -f \"$0\"\nexec \(cmd)\n".write(to: script, atomically: true, encoding: .utf8)
            chmod(script.path, 0o700)
            NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        NSWorkspace.shared.open([cur.url.resolvingSymlinksInPath()], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func addFavorite() {
        guard localOnly(cur, "Favoriten") else { return }
        let u = ArchiveStore.shared.realFolder(cur.url)
        guard !favorites.contains(u) else { status = "„\(u.lastPathComponent)“ ist schon ein Favorit"; return }
        favorites.append(u)
        saveFavorites()
        status = "„\(u.path == "/" ? "/" : u.lastPathComponent)“ zu den Favoriten hinzugefügt"
    }

    func removeFavorite(_ u: URL) {
        favorites.removeAll { $0 == u }
        saveFavorites()
    }

    private func saveFavorites() { UserDefaults.standard.set(favorites.map(\.path), forKey: "favorites") }

    // MARK: Server

    func connect(_ host: RemoteHost, into pane: Pane) async throws {
        let c = try await SFTPConnection.connect(host)
        SFTPRegistry.shared.add(c)
        recentHosts.removeAll { $0.title == host.title }
        recentHosts.insert(host, at: 0)
        recentHosts = Array(recentHosts.prefix(8))
        if let data = try? JSONEncoder().encode(recentHosts) { UserDefaults.standard.set(data, forKey: "recentHosts") }
        var path = c.home
        if let p = host.path?.trimmingCharacters(in: .whitespaces), !p.isEmpty {
            path = p.hasPrefix("/") ? p : SFTPConnection.join(c.home, p)
        }
        pane.attach(c, path: path)
        status = "Verbunden mit \(host.title)"
    }

    /// Trennt das Panel vom Server; die Verbindung endet, wenn kein Tab sie mehr nutzt
    func disconnect(_ pane: Pane) {
        guard let c = pane.remote else { return }
        pane.detach()
        let inUse = panes.contains { p in p.remote === c || p.tabs.contains { $0.remote === c } }
        if !inUse {
            SFTPRegistry.shared.remove(c)
            Task.detached { c.disconnect() }
        }
        status = "Verbindung zu \(c.host.title) getrennt"
    }

    // MARK: Dateioperationen

    func view() {
        guard let c = cur.current, !c.isParent else { return }
        if let r = cur.remote {
            guard !c.isDir else { return }
            status = "Lade „\(c.name)“ …"
            let path = c.url.path
            Task {
                let res = await Task.detached { Result { try r.downloadToTemp(path) } }.value
                status = ""
                switch res {
                case .success(let local): QuickLook.shared.toggle(local)
                case .failure(let e): Dialogs.error("Übersicht nicht möglich", e.localizedDescription)
                }
            }
            return
        }
        if c.isDir && !c.isPackage { cur.computeSize(c) }       // Ordner: Größe in der Spalte
        else { QuickLook.shared.toggle(c.url) }
    }

    nonisolated static func folderSize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        let e = FileManager.default.enumerator(at: url.resolvingSymlinksInPath(),
                                               includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        while let u = e?.nextObject() as? URL {
            total += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    func edit() {
        guard let c = cur.current, !c.isParent, !c.isDir else { return }
        // bevorzugter Texteditor des Systems
        let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText)
            ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        if let r = cur.remote {
            let path = c.url.path
            Task {
                let res = await Task.detached { Result { try r.downloadToTemp(path) } }.value
                switch res {
                case .success(let local):
                    NSWorkspace.shared.open([local], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration(),
                                            completionHandler: nil)
                    status = "Kopie geöffnet – Änderungen werden nicht auf den Server geladen (F5 lädt hoch)."
                case .failure(let e): Dialogs.error("Öffnen fehlgeschlagen", e.localizedDescription)
                }
            }
            return
        }
        if cur.isArchive { status = "Hinweis: Änderungen an Dateien aus Archiven werden nicht zurückgeschrieben." }
        NSWorkspace.shared.open([c.url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    func rename() {
        guard tool == nil, writable(cur), let c = cur.current, !c.isParent else { return }
        guard let new = Dialogs.prompt("Umbenennen", initial: c.name, ok: "Umbenennen", selectBaseName: !c.isDir),
              new != c.name else { return }
        if let r = cur.remote {
            let (from, to) = (c.url.path, SFTPConnection.join(cur.url.path, new))
            remoteTask("Umbenennen") { try r.rename(from, to) } done: { [weak self] in self?.cur.reload(select: new) }
            return
        }
        let target = c.url.deletingLastPathComponent().appendingPathComponent(new)
        do {
            try fm.moveItem(at: c.url, to: target)
            record("Umbenennen", [.moved(from: c.url, to: target)])
            cur.reload(select: new)
        } catch { Dialogs.error("Umbenennen fehlgeschlagen", error.localizedDescription) }
    }

    func makeFolder() {
        guard tool == nil, writable(cur) else { return }
        guard let name = Dialogs.prompt("Neuer Ordner", "in \(cur.displayPath)", initial: "Neuer Ordner", ok: "Anlegen") else { return }
        if let r = cur.remote {
            let path = SFTPConnection.join(cur.url.path, name)
            remoteTask("Ordner anlegen") { try r.mkdir(path) } done: { [weak self] in self?.cur.reload(select: name) }
            return
        }
        let u = cur.url.appendingPathComponent(name)
        do {
            try fm.createDirectory(at: u, withIntermediateDirectories: false)
            record("Neuer Ordner", [.created(u)])
            cur.reload(select: name)
        } catch { Dialogs.error("Ordner konnte nicht angelegt werden", error.localizedDescription) }
    }

    func newFile() {
        guard tool == nil, localOnly(cur, "Neue Datei"), writable(cur) else { return }
        guard let name = Dialogs.prompt("Neue Datei", "in \(cur.displayPath)", initial: "Neue Datei.txt",
                                        ok: "Anlegen", selectBaseName: true) else { return }
        let u = cur.url.appendingPathComponent(name)
        guard !fm.fileExists(atPath: u.path) else { return Dialogs.error("„\(name)“ existiert bereits", "") }
        guard !name.contains("/"), fm.createFile(atPath: u.path, contents: nil) else {
            return Dialogs.error("Datei konnte nicht angelegt werden", name)
        }
        record("Neue Datei", [.created(u)])
        cur.reload(select: name)
        edit()
    }

    func trash() {
        guard tool == nil, writable(cur) else { return }
        let src = cur.targetItems()
        guard !src.isEmpty else { return }
        let what = src.count == 1 ? "„\(src[0].name)“" : "\(src.count) Objekte"
        if let r = cur.remote {
            guard Dialogs.confirm("\(what) auf \(r.host.title) endgültig löschen?",
                                  "Server haben keinen Papierkorb – das lässt sich nicht rückgängig machen.",
                                  ok: "Endgültig löschen") else { return }
            let list = src.map { ($0.url.path, $0.isDir && !$0.isSymlink) }
            remoteTask("Löschen") { for (p, d) in list { try r.remove(p, isDir: d) } } done: { [weak self] in
                self?.cur.marked = []; self?.cur.reload(); self?.status = "\(what) gelöscht"
            }
            return
        }
        guard Dialogs.confirm("\(what) in den Papierkorb legen?", "⌘Z holt sie zurück.",
                              ok: "In den Papierkorb") else { return }
        var errs: [String] = []
        var steps: [UndoStep] = []
        for i in src {
            var res: NSURL?
            do {
                try fm.trashItem(at: i.url, resultingItemURL: &res)
                if let res { steps.append(.trashed(original: i.url, trash: res as URL)) }
            } catch { errs.append("\(i.name): \(error.localizedDescription)") }
        }
        record("In den Papierkorb", steps)
        cur.marked = []
        reloadAll()
        status = errs.isEmpty ? "\(what) im Papierkorb – ⌘Z holt sie zurück" : ""
        if !errs.isEmpty { Dialogs.error("Nicht alles konnte gelöscht werden", errs.joined(separator: "\n")) }
    }

    /// Kurze Serveraktion im Hintergrund mit Fehlermeldung
    private func remoteTask(_ what: String, _ work: @escaping @Sendable () throws -> Void, done: @escaping () -> Void) {
        status = "\(what) …"
        Task {
            let res = await Task.detached { Result { try work() } }.value
            status = ""
            if case .failure(let e) = res { Dialogs.error("\(what) fehlgeschlagen", e.localizedDescription) }
            done()
        }
    }

    func transfer(move: Bool) {
        guard tool == nil, !transferring, writable(other), !move || writable(cur) else { return }
        let src = cur.targetItems()
        guard !src.isEmpty else { return }
        let what = src.count == 1 ? "„\(src[0].name)“" : "\(src.count) Objekte"
        let verb = move ? "verschieben" : (cur.isRemote ? "herunterladen" : (other.isRemote ? "hochladen" : "kopieren"))
        guard Dialogs.confirm("\(what) \(verb)?", "Ziel: \(other.displayPath)",
                              ok: verb.prefix(1).uppercased() + verb.dropFirst()) else { return }
        if cur.isRemote || other.isRemote {
            if cur.isRemote && other.isRemote {
                return Dialogs.error("Nicht möglich", "Zwischen zwei Servern kann nicht direkt kopiert werden.")
            }
            let (from, to) = (cur, other)
            Task { await remoteTransfer(src.map { ($0.url, $0.name, $0.isDir && !$0.isSymlink) }, from: from, to: to, move: move) }
            return
        }
        let dst = other.url
        Task { await runTransfer(src.map(\.url), to: dst, move: move) }
    }

    /// Ziehen & Ablegen aus dem Finder oder dem anderen Panel (⌘ beim Ablegen = verschieben)
    func handleDrop(_ providers: [NSItemProvider], onto pane: Pane) {
        final class Box: @unchecked Sendable { var urls: [URL] = []; let lock = NSLock() }
        let box = Box(), group = DispatchGroup()
        let move = NSEvent.modifierFlags.contains(.command)
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { u, _ in
                if let u { box.lock.lock(); box.urls.append(u); box.lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.drop(box.urls, onto: pane, move: move) }
        }
    }

    func drop(_ urls: [URL], onto pane: Pane, move: Bool) {
        active = pane.index
        guard tool == nil, !transferring, writable(pane) else { return }
        let local = urls.filter(\.isFileURL)
        if pane.isRemote {
            let src = local.map { u -> (url: URL, name: String, isDir: Bool) in
                var d: ObjCBool = false
                fm.fileExists(atPath: u.path, isDirectory: &d)
                return (u, u.lastPathComponent, d.boolValue)
            }
            guard !src.isEmpty else { return }
            Task { await remoteTransfer(src, from: nil, to: pane, move: move) }
            return
        }
        let target = pane.url.resolvingSymlinksInPath().path
        let src = local.filter { $0.deletingLastPathComponent().resolvingSymlinksInPath().path != target }
        guard !src.isEmpty else { return }
        Task { await runTransfer(src, to: pane.url, move: move) }
    }

    func cancelRunning() { cancelRequested = true; status = "Breche ab …" }

    private func uniqueURL(_ u: URL) -> URL {
        let base = u.deletingPathExtension().lastPathComponent, ext = u.pathExtension
        var n = 2, c = u
        while fm.fileExists(atPath: c.path) {
            let name = "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)")
            c = u.deletingLastPathComponent().appendingPathComponent(name); n += 1
        }
        return c
    }

    private func uniqueName(_ name: String, taken: Set<String>) -> String {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var n = 2, c = name
        while taken.contains(c) { c = "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"); n += 1 }
        return c
    }

    private func runTransfer(_ src: [URL], to dst: URL, move: Bool) async {
        transferring = true
        cancelRequested = false
        defer { transferring = false }
        var errors: [String] = []
        var policy: Dialogs.Conflict?
        var firstName: String?
        var steps: [UndoStep] = []
        for (i, s) in src.enumerated() {
            if cancelRequested { break }
            status = "\(move ? "Verschiebe" : "Kopiere") \(i + 1)/\(src.count): \(s.lastPathComponent)"
            var d = dst.appendingPathComponent(s.lastPathComponent)
            // echte Pfade vergleichen, sonst täuschen symbolische Links
            func real(_ u: URL) -> String {
                u.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(u.lastPathComponent).path
            }
            let (rs, rd) = (real(s), real(d))
            let same = rs == rd
            if rd.hasPrefix(rs + "/") || (same && move) {
                errors.append("\(s.lastPathComponent): Ziel liegt in der Quelle oder ist identisch"); continue
            }
            // Ersetzen darf nie einen Ordner wegräumen, der die Quelle selbst enthält
            var replace = false
            if !same && rs.hasPrefix(rd + "/") {
                errors.append("\(s.lastPathComponent): Die Quelle liegt im Ziel, das ersetzt würde"); continue
            }
            if same { d = uniqueURL(d) }
            else if fm.fileExists(atPath: d.path) {
                var choice = policy
                if choice == nil {
                    let (c, all) = Dialogs.conflict(d.lastPathComponent)
                    choice = c; if all { policy = c }
                }
                switch choice! {
                case .cancel: cancelRequested = true; continue
                case .skip: continue
                case .keepBoth: d = uniqueURL(d)
                case .replace: replace = true
                }
            }
            let (from, to, rep) = (s, d, replace)
            let result: Result<URL?, Error> = await Task.detached {
                Result {
                    let fm = FileManager.default
                    var trashed: NSURL?
                    if rep { try fm.trashItem(at: to, resultingItemURL: &trashed) }
                    if move { try fm.moveItem(at: from, to: to) } else { try fm.copyItem(at: from, to: to) }
                    return trashed as URL?
                }
            }.value
            switch result {
            case .failure(let e): errors.append("\(s.lastPathComponent): \(e.localizedDescription)")
            case .success(let trashed):
                if let trashed { steps.append(.trashed(original: d, trash: trashed)) }
                steps.append(move ? .moved(from: s, to: d) : .created(d))
                if firstName == nil { firstName = d.lastPathComponent }
            }
        }
        record(move ? "Verschieben" : "Kopieren", steps)
        cur.marked = []
        reloadAll()
        if let firstName, let p = panes.first(where: { $0.url == dst }) { p.select(name: firstName) }
        status = cancelRequested ? "Abgebrochen" : (errors.isEmpty ? "Fertig" : "Fertig mit Fehlern")
        if !errors.isEmpty { Dialogs.error("Nicht alles konnte übertragen werden", errors.joined(separator: "\n")) }
    }

    /// Herunter- bzw. Hochladen zwischen Server und lokalem Ordner
    private func remoteTransfer(_ src: [(url: URL, name: String, isDir: Bool)], from source: Pane?, to target: Pane,
                                move: Bool) async {
        let download = source?.isRemote == true
        guard let r = download ? source?.remote : target.remote else { return }
        transferring = true
        cancelRequested = false
        defer { transferring = false }
        var errors: [String] = []
        var policy: Dialogs.Conflict?
        var steps: [UndoStep] = []
        var taken = Set(target.items.map(\.name))
        var firstName: String?
        for (i, s) in src.enumerated() {
            if cancelRequested { break }
            status = "\(download ? "Lade herunter" : "Lade hoch") \(i + 1)/\(src.count): \(s.name)"
            var name = s.name
            var replace = false
            let exists = download ? fm.fileExists(atPath: target.url.appendingPathComponent(name).path) : taken.contains(name)
            if exists {
                var choice = policy
                if choice == nil {
                    let (c, all) = Dialogs.conflict(name)
                    choice = c; if all { policy = c }
                }
                switch choice! {
                case .cancel: cancelRequested = true; continue
                case .skip: continue
                case .keepBoth:
                    name = download ? uniqueURL(target.url.appendingPathComponent(name)).lastPathComponent
                        : uniqueName(name, taken: taken)
                case .replace: replace = true
                }
            }
            taken.insert(name)
            let localDst = target.url.appendingPathComponent(name)
            let remoteDst = SFTPConnection.join(target.url.path, name)
            let existingRemoteIsDir = target.items.first { $0.name == name }.map { $0.isDir && !$0.isSymlink } ?? false
            let (item, rep) = (s, replace)
            let result: Result<URL?, Error> = await Task.detached {
                Result {
                    var trashed: NSURL?
                    if download {
                        if rep { try FileManager.default.trashItem(at: localDst, resultingItemURL: &trashed) }
                        try r.download(item.url.path, to: localDst)
                        if move { try r.remove(item.url.path, isDir: item.isDir) }
                    } else {
                        if rep && (existingRemoteIsDir || item.isDir) { try r.remove(remoteDst, isDir: existingRemoteIsDir) }
                        try r.upload(item.url, to: remoteDst)
                        if move { try FileManager.default.trashItem(at: item.url, resultingItemURL: nil) }
                    }
                    return trashed as URL?
                }
            }.value
            switch result {
            case .failure(let e): errors.append("\(s.name): \(e.localizedDescription)")
            case .success(let trashed):
                // Rückgängig nur für das, was lokal entstanden ist
                if download && !move {
                    if let trashed { steps.append(.trashed(original: localDst, trash: trashed)) }
                    steps.append(.created(localDst))
                }
                if firstName == nil { firstName = name }
            }
        }
        record("Herunterladen", steps)
        source?.marked = []
        reloadAll()
        if let firstName { target.reload(select: firstName) }
        status = cancelRequested ? "Abgebrochen" : (errors.isEmpty ? "Fertig" : "Fertig mit Fehlern")
        if !errors.isEmpty { Dialogs.error("Nicht alles konnte übertragen werden", errors.joined(separator: "\n")) }
    }

    /// ⌥F5: markierte Einträge als ZIP ins andere Panel packen
    func pack() {
        guard tool == nil, !transferring, localOnly(cur, "Packen"), localOnly(other, "Packen"), writable(other) else { return }
        let src = cur.targets()
        guard !src.isEmpty else { return }
        let what = src.count == 1 ? "„\(src[0].lastPathComponent)“" : "\(src.count) Objekte"
        let base = src.count == 1 ? src[0].deletingPathExtension().lastPathComponent : cur.title
        guard var name = Dialogs.prompt("\(what) packen", "Ziel: \(other.displayPath)", initial: base + ".zip",
                                        ok: "Packen", selectBaseName: true) else { return }
        if !name.lowercased().hasSuffix(".zip") { name += ".zip" }
        let dst = other.url.appendingPathComponent(name)
        if src.contains(where: { dst.resolvingSymlinksInPath().path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }) {
            return Dialogs.error("Packen nicht möglich", "Das Ziel liegt in einem der zu packenden Ordner.")
        }
        if fm.fileExists(atPath: dst.path) {
            guard Dialogs.confirm("„\(name)“ existiert bereits.", "Die vorhandene Datei kommt in den Papierkorb.",
                                  ok: "Ersetzen") else { return }
            do { try fm.trashItem(at: dst, resultingItemURL: nil) }
            catch { return Dialogs.error("Packen nicht möglich", error.localizedDescription) }
        }
        let (dir, names) = (cur.url, src.map(\.lastPathComponent))
        transferring = true
        status = "Packe \(what) …"
        Task {
            let err = await Task.detached { Self.zip(names, in: dir, to: dst) }.value
            transferring = false
            cur.marked = []
            reloadAll()
            if let err {
                status = "Packen fehlgeschlagen"
                Dialogs.error("Packen fehlgeschlagen", err)
            } else {
                record("Packen", [.created(dst)])
                status = "„\(name)“ erstellt"
                other.select(name: name)
            }
        }
    }

    nonisolated static func zip(_ names: [String], in dir: URL, to dst: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        // „./“ davor, damit Namen mit „-“ nicht als Optionen gelten; -y speichert Links als Links
        p.arguments = ["-r", "-y", "-q", dst.path] + names.map { "./" + $0 }
        p.currentDirectoryURL = dir.resolvingSymlinksInPath()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        let err = Pipe()
        p.standardError = err
        do { try p.run() } catch { return error.localizedDescription }
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus == 0 { return nil }
        try? FileManager.default.removeItem(at: dst)
        return String(decoding: data, as: UTF8.self).isEmpty ? "zip meldet Fehler \(p.terminationStatus)"
            : String(decoding: data.prefix(600), as: UTF8.self)
    }

    // MARK: Befehlszeile

    func runCommand() {
        let c = command.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return }
        command = ""
        if c == "cd" || c.hasPrefix("cd ") {
            let arg = String(c.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            go(cur, to: arg.isEmpty ? (cur.remote?.home ?? "~") : arg)
            return
        }
        output += "\(cur.remote.map { $0.host.title + " " } ?? "")\(cur.title) $ \(c)\n"
        showOutput = true
        if let r = cur.remote {   // auf dem Server ausführen
            let path = cur.url.path
            Task {
                output += await Task.detached { r.exec(c, in: path) }.value
                cur.reload()
            }
            return
        }
        let dir = cur.url.resolvingSymlinksInPath()
        Task {
            let out = await Task.detached { Self.exec(c, in: dir) }.value
            output += out
            reloadAll()
        }
    }

    nonisolated static func exec(_ cmd: String, in dir: URL) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", cmd]
        p.currentDirectoryURL = dir
        p.standardInput = FileHandle.nullDevice   // Befehle, die auf Eingabe warten, hängen sonst ewig
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return "Fehler: \(error.localizedDescription)\n" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
