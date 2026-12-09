import Foundation
import AppKit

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
    private(set) var renameSources: [URL] = []
    @Published var volumes: [(name: String, url: URL)] = []

    private var monitor: Any?
    private let fm = FileManager.default

    var cur: Pane { panes[active] }
    var other: Pane { panes[1 - active] }

    init() {
        let home = fm.homeDirectoryForCurrentUser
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
        refreshVolumes()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAll(); self?.refreshVolumes() }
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
        pane.navigate(to: u)
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    // MARK: Tastatur (Total-Commander-artig)

    func installKeyMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            let handled = MainActor.assumeIsolated { self.handleKey(e) }
            return handled ? nil : e
        }
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard NSApp.modalWindow == nil, tool == nil, let window = e.window,
              window.sheetParent == nil, window.attachedSheet == nil else { return false }
        if window.firstResponder is NSText { return false }   // Eingabefeld hat Vorrang
        let f = e.modifierFlags.intersection([.shift, .control, .option, .command])
        let cmd = f.contains(.command), shift = f.contains(.shift)
        let plain = f.isEmpty

        let ctrl = f.contains(.control)
        switch e.keyCode {
        case 48 where ctrl: cur.cycleTab(shift ? -1 : 1); return true  // ⌃Tab
        case 17 where f == .command: cur.newTab(); return true         // ⌘T
        case 13 where f == .command && cur.tabs.count > 1: cur.closeTab(cur.tabIndex); return true  // ⌘W
        case 98 where f == .option: openSearch(); return true          // ⌥F7
        case 3 where f == .command: openSearch(); return true          // ⌘F
        case 46 where f == .control: openRename(); return true         // ⌃M
        case 120 where f == .shift: openCompare(); return true         // ⇧F2
        case 48: active = 1 - active; return true                      // Tab: Panel wechseln
        case 126 where plain || shift: cur.move(-1, extendMark: shift); return true
        case 125 where plain || shift: cur.move(1, extendMark: shift); return true
        case 126 where cmd: cur.goUp(); return true
        case 125 where cmd: cur.open(); return true
        case 116 where plain: cur.move(-20); return true               // Bild ↑
        case 121 where plain: cur.move(20); return true                // Bild ↓
        case 115 where plain: cur.cursor = 0; return true              // Pos1
        case 119 where plain: cur.cursor = max(cur.items.count - 1, 0); return true
        case 36 where plain, 76 where plain: cur.open(); return true               // Enter
        case 51 where plain: cur.goUp(); return true                   // Backspace
        case 51 where cmd, 117 where plain: trash(); return true       // ⌘⌫ / Entf
        case 49 where plain:                                           // Leertaste: markieren
            if let c = cur.current { cur.toggleMark(c) }
            cur.move(1); return true
        case 0 where cmd: cur.markAll(); return true                   // ⌘A
        case 15 where cmd: reloadAll(); return true                    // ⌘R
        case 47 where cmd && shift:                                    // ⌘⇧. versteckte Dateien
            panes.forEach { $0.showHidden.toggle(); $0.reload() }; return true
        case 123 where cmd: other.navigate(to: cur.url); return true   // ⌘← Ziel = dieser Ordner
        case 124 where cmd: other.navigate(to: cur.url); return true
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

    // MARK: Dateioperationen

    func view() {
        guard let c = cur.current, !c.isParent else { return }
        if c.isDir {
            status = "Berechne Größe von „\(c.name)“ …"
            let u = c.url
            Task {
                let size = await Task.detached { Self.folderSize(u) }.value
                status = "„\(c.name)“: \(Fmt.bytes(size))"
            }
        } else {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
            p.arguments = ["-p", c.url.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
        }
    }

    nonisolated static func folderSize(_ url: URL) -> Int64 {
        var total: Int64 = 0
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        while let u = e?.nextObject() as? URL {
            total += Int64((try? u.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    func edit() {
        if cur.isArchive { status = "Hinweis: Änderungen an Dateien aus Archiven werden nicht zurückgeschrieben." }
        guard let c = cur.current, !c.isParent, !c.isDir else { return }
        NSWorkspace.shared.open([c.url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    func rename() {
        guard tool == nil, writable(cur), let c = cur.current, !c.isParent else { return }
        guard let new = Dialogs.prompt("Umbenennen", initial: c.name, ok: "Umbenennen"), new != c.name else { return }
        do {
            try fm.moveItem(at: c.url, to: c.url.deletingLastPathComponent().appendingPathComponent(new))
            cur.reload(select: new)
        } catch { Dialogs.error("Umbenennen fehlgeschlagen", error.localizedDescription) }
    }

    func makeFolder() {
        guard tool == nil, writable(cur) else { return }
        guard let name = Dialogs.prompt("Neuer Ordner", "in \(cur.url.path)", initial: "Neuer Ordner", ok: "Anlegen") else { return }
        do {
            try fm.createDirectory(at: cur.url.appendingPathComponent(name), withIntermediateDirectories: false)
            cur.reload(select: name)
        } catch { Dialogs.error("Ordner konnte nicht angelegt werden", error.localizedDescription) }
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
        if !errs.isEmpty { Dialogs.error("Nicht alles konnte gelöscht werden", errs.joined(separator: "\n")) }
    }

    func transfer(move: Bool) {
        guard tool == nil, writable(other), !move || writable(cur) else { return }
        let src = cur.targets()
        guard !src.isEmpty else { return }
        let dst = other.url
        let what = src.count == 1 ? "„\(src[0].lastPathComponent)“" : "\(src.count) Objekte"
        guard Dialogs.confirm("\(what) \(move ? "verschieben" : "kopieren")?", "Ziel: \(dst.path)",
                              ok: move ? "Verschieben" : "Kopieren") else { return }
        Task { await runTransfer(src, to: dst, move: move) }
    }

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
        var errors: [String] = []
        var policy: Dialogs.Conflict?
        for (i, s) in src.enumerated() {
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
                case .cancel: status = "Abgebrochen"; reloadAll(); return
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
        }
        cur.marked = []
        reloadAll()
        status = errors.isEmpty ? "Fertig" : "Fertig mit Fehlern"
        if !errors.isEmpty { Dialogs.error("Nicht alles konnte übertragen werden", errors.joined(separator: "\n")) }
    }

    // MARK: Befehlszeile

    func runCommand() {
        let c = command.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return }
        command = ""
        if c == "cd" || c.hasPrefix("cd ") {
            go(cur, to: String(c.dropFirst(2)).trimmingCharacters(in: .whitespaces).isEmpty ? "~"
               : String(c.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            return
        }
        let dir = cur.url
        output += "\(dir.lastPathComponent) $ \(c)\n"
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
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return "Fehler: \(error.localizedDescription)\n" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
