import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers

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
    private(set) var renameSources: [URL] = []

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
        favorites = (UserDefaults.standard.stringArray(forKey: "favorites") ?? []).map { URL(fileURLWithPath: $0) }
        // Fenstertitel, Werkzeugleiste und Befehlszeile hängen vom Ordner des aktiven Panels ab
        for p in panes {
            Publishers.MergeMany(p.$url.map { _ in () }.eraseToAnyPublisher(),
                                 p.$back.map { _ in () }.eraseToAnyPublisher(),
                                 p.$forward.map { _ in () }.eraseToAnyPublisher(),
                                 p.$showHidden.map { _ in () }.eraseToAnyPublisher())
                .sink { [weak self] in self?.objectWillChange.send() }
                .store(in: &bag)
        }
        refreshVolumes()
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAll(); self?.refreshVolumes() }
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

    func reloadAll() { panes.forEach { $0.reload() } }

    func go(_ pane: Pane, to path: String) {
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

    // MARK: Tastatur (Total-Commander-artig)

    func installKeyMonitor() {
        guard monitors.isEmpty else { return }
        DragOut.shared.install()
        QuickLook.shared.keyHandler = { [weak self] e in
            guard let self else { return false }
            let h = self.handleKey(e)
            QuickLook.shared.follow(self.cur.current.flatMap { $0.isParent ? nil : $0.url })
            return h
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard let self else { return e }
            let handled = MainActor.assumeIsolated { () -> Bool in
                let h = self.handleKey(e)
                QuickLook.shared.follow(self.cur.current.flatMap { $0.isParent ? nil : $0.url })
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

        switch e.keyCode {
        case 53 where ql, 49 where ql && plain, 99 where ql && plain:   // Esc/Leertaste/F3 schließt Übersicht
            QuickLook.shared.close(); return true
        case 48 where ctrl: cur.cycleTab(shift ? -1 : 1); return true  // ⌃Tab
        case 17 where f == .command: cur.newTab(); return true         // ⌘T
        case 13 where f == .command && cur.tabs.count > 1: cur.closeTab(cur.tabIndex); return true  // ⌘W
        case 98 where f == .option: openSearch(); return true          // ⌥F7
        case 3 where f == .command: openSearch(); return true          // ⌘F
        case 46 where f == .control: openRename(); return true         // ⌃M
        case 120 where f == .shift: openCompare(); return true         // ⇧F2
        case 118 where f == .shift: newFile(); return true             // ⇧F4
        case 96 where f == .option: pack(); return true                // ⌥F5
        case 48 where plain: active = 1 - active; return true          // Tab: Panel wechseln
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

    func openSearch() { if tool == nil { tool = .search } }
    func openCompare() { if tool == nil { tool = .compare } }
    func openRename() {
        guard tool == nil, writable(cur) else { return }
        renameSources = cur.targets()
        if !renameSources.isEmpty { tool = .rename }
    }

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
            status = "\(plan.filter(\.changed).count) Objekte umbenannt"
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

    // MARK: Markieren

    func selectPattern(select: Bool) {
        guard tool == nil, let p = Dialogs.prompt(select ? "Gruppe markieren" : "Gruppe abwählen",
                                                  "Platzhalter * und ?, mehrere Muster mit ; trennen",
                                                  initial: lastPattern, ok: select ? "Markieren" : "Abwählen")
        else { return }
        lastPattern = p
        cur.selectPattern(p, select: select)
    }

    // MARK: Panels & Orte

    func swapPanels() {
        let (a, b) = (panes[0].url, panes[1].url)
        panes[0].navigate(to: b)
        panes[1].navigate(to: a)
    }

    func copyPaths() {
        let paths = cur.targets().map { ArchiveStore.shared.displayPath($0) }
        let text = paths.isEmpty ? cur.displayPath : paths.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status = paths.count > 1 ? "\(paths.count) Pfade kopiert" : "Pfad kopiert: \(text)"
    }

    func revealInFinder() {
        let t = cur.targets()
        if t.isEmpty { NSWorkspace.shared.open(cur.url) }
        else { NSWorkspace.shared.activateFileViewerSelecting(t) }
    }

    func openTerminal() {
        NSWorkspace.shared.open([cur.url.resolvingSymlinksInPath()],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func addFavorite() {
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

    // MARK: Dateioperationen

    func view() {
        guard let c = cur.current, !c.isParent else { return }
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
        if cur.isArchive { status = "Hinweis: Änderungen an Dateien aus Archiven werden nicht zurückgeschrieben." }
        guard let c = cur.current, !c.isParent, !c.isDir else { return }
        // bevorzugter Texteditor des Systems
        let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText)
            ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([c.url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    func rename() {
        guard tool == nil, writable(cur), let c = cur.current, !c.isParent else { return }
        guard let new = Dialogs.prompt("Umbenennen", initial: c.name, ok: "Umbenennen", selectBaseName: !c.isDir),
              new != c.name else { return }
        do {
            try fm.moveItem(at: c.url, to: c.url.deletingLastPathComponent().appendingPathComponent(new))
            cur.reload(select: new)
        } catch { Dialogs.error("Umbenennen fehlgeschlagen", error.localizedDescription) }
    }

    func makeFolder() {
        guard tool == nil, writable(cur) else { return }
        guard let name = Dialogs.prompt("Neuer Ordner", "in \(cur.displayPath)", initial: "Neuer Ordner", ok: "Anlegen") else { return }
        do {
            try fm.createDirectory(at: cur.url.appendingPathComponent(name), withIntermediateDirectories: false)
            cur.reload(select: name)
        } catch { Dialogs.error("Ordner konnte nicht angelegt werden", error.localizedDescription) }
    }

    func newFile() {
        guard tool == nil, writable(cur) else { return }
        guard let name = Dialogs.prompt("Neue Datei", "in \(cur.displayPath)", initial: "Neue Datei.txt",
                                        ok: "Anlegen", selectBaseName: true) else { return }
        let u = cur.url.appendingPathComponent(name)
        guard !fm.fileExists(atPath: u.path) else { return Dialogs.error("„\(name)“ existiert bereits", "") }
        guard !name.contains("/"), fm.createFile(atPath: u.path, contents: nil) else {
            return Dialogs.error("Datei konnte nicht angelegt werden", name)
        }
        cur.reload(select: name)
        edit()
    }

    func trash() {
        guard tool == nil, writable(cur) else { return }
        let src = cur.targets()
        guard !src.isEmpty else { return }
        let what = src.count == 1 ? "„\(src[0].lastPathComponent)“" : "\(src.count) Objekte"
        guard Dialogs.confirm("\(what) in den Papierkorb legen?", "Die Dateien lassen sich aus dem Papierkorb wiederherstellen.",
                              ok: "In den Papierkorb") else { return }
        var errs: [String] = []
        for u in src {
            do { try fm.trashItem(at: u, resultingItemURL: nil) }
            catch { errs.append("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        cur.marked = []
        reloadAll()
        status = errs.isEmpty ? "\(what) im Papierkorb" : ""
        if !errs.isEmpty { Dialogs.error("Nicht alles konnte gelöscht werden", errs.joined(separator: "\n")) }
    }

    func transfer(move: Bool) {
        guard tool == nil, !transferring, writable(other), !move || writable(cur) else { return }
        let src = cur.targets()
        guard !src.isEmpty else { return }
        let dst = other.url
        let what = src.count == 1 ? "„\(src[0].lastPathComponent)“" : "\(src.count) Objekte"
        guard Dialogs.confirm("\(what) \(move ? "verschieben" : "kopieren")?", "Ziel: \(other.displayPath)",
                              ok: move ? "Verschieben" : "Kopieren") else { return }
        Task { await runTransfer(src, to: dst, move: move) }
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
        let target = pane.url.resolvingSymlinksInPath().path
        let src = urls.filter { $0.deletingLastPathComponent().resolvingSymlinksInPath().path != target }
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

    private func runTransfer(_ src: [URL], to dst: URL, move: Bool) async {
        transferring = true
        cancelRequested = false
        defer { transferring = false }
        var errors: [String] = []
        var policy: Dialogs.Conflict?
        var firstName: String?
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
            let result: Result<Void, Error> = await Task.detached {
                Result {
                    let fm = FileManager.default
                    if rep { try fm.trashItem(at: to, resultingItemURL: nil) }
                    if move { try fm.moveItem(at: from, to: to) } else { try fm.copyItem(at: from, to: to) }
                }
            }.value
            if case .failure(let e) = result { errors.append("\(s.lastPathComponent): \(e.localizedDescription)") }
            else if firstName == nil { firstName = d.lastPathComponent }
        }
        cur.marked = []
        reloadAll()
        if let firstName, let p = panes.first(where: { $0.url == dst }) { p.select(name: firstName) }
        status = cancelRequested ? "Abgebrochen" : (errors.isEmpty ? "Fertig" : "Fertig mit Fehlern")
        if !errors.isEmpty { Dialogs.error("Nicht alles konnte übertragen werden", errors.joined(separator: "\n")) }
    }

    /// ⌥F5: markierte Einträge als ZIP ins andere Panel packen
    func pack() {
        guard tool == nil, !transferring, writable(other) else { return }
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
            go(cur, to: arg.isEmpty ? "~" : arg)
            return
        }
        let dir = cur.url.resolvingSymlinksInPath()
        output += "\(cur.title) $ \(c)\n"
        showOutput = true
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
