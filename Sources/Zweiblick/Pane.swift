import Foundation
import AppKit

struct PaneTab {
    var url: URL
    var cursorName: String?
    var sortKey: SortKey = .name
    var ascending = true
    var back: [URL] = []
    var forward: [URL] = []
    var remote: SFTPConnection?
    var title: String { url.path == "/" ? "/" : url.lastPathComponent }
}

/// Ein Glied der Pfadleiste
struct Crumb: Identifiable {
    let title: String
    let url: URL
    let icon: String?
    var id: String { url.absoluteString }
}

struct VolumeInfo { let free: Int64; let total: Int64 }

@MainActor
final class Pane: ObservableObject {
    let index: Int
    @Published var url: URL
    @Published var items: [FileItem] = []
    @Published var cursor = 0
    @Published var marked: Set<URL> = []
    @Published var sortKey: SortKey = .name
    @Published var ascending = true
    @Published var showHidden = false
    @Published var error: String?
    @Published var tabs: [PaneTab] = []
    @Published var tabIndex = 0
    @Published var busy: String?
    /// Berechnete Ordnergrößen (-1 = wird berechnet)
    @Published var dirSizes: [URL: Int64] = [:]
    @Published var volume: VolumeInfo?
    @Published var editingPath = false
    @Published private(set) var back: [URL] = []
    @Published private(set) var forward: [URL] = []
    /// Schnellfilter: nil = aus, sonst nur passende Einträge zeigen
    @Published var filter: String? { didSet { if filter != oldValue { applyFilter() } } }
    @Published private(set) var git: GitInfo?
    @Published private(set) var gitStates: [String: GitState] = [:]
    /// SFTP-Verbindung, wenn das Panel einen Server zeigt
    @Published private(set) var remote: SFTPConnection?

    private var allItems: [FileItem] = []
    private var searchBuffer = ""
    private var lastKey = Date.distantPast
    private let fm = FileManager.default
    private var watcher: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?
    private var gitTask: Task<Void, Never>?
    private var loadToken = 0
    private var lastLocal: URL

    private static let rootName: String =
        (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "/"

    init(index: Int, url: URL) {
        self.index = index
        self.url = url
        lastLocal = url
        tabs = [PaneTab(url: url)]
        reload()
        watch()
    }

    /// Gespeicherte Tabs wiederherstellen
    func restoreTabs(_ urls: [URL], index: Int) {
        guard !urls.isEmpty else { return }
        tabs = urls.map { PaneTab(url: $0) }
        tabIndex = min(max(index, 0), tabs.count - 1)
        show(tabs[tabIndex])
    }

    var isArchive: Bool { remote == nil && ArchiveStore.shared.mount(containing: url) != nil }
    var isRemote: Bool { remote != nil }
    var displayPath: String {
        if let remote { return "\(remote.host.title):\(url.path)" }
        return ArchiveStore.shared.displayPath(url)
    }
    var title: String { crumbs.last?.title ?? "/" }

    /// Pfadleiste – Archive erscheinen als ein Glied mit ihrem Dateinamen, Server mit ihrem Namen
    var crumbs: [Crumb] {
        if let r = remote {
            var list = [Crumb(title: r.host.title, url: r.url("/"), icon: "server.rack")]
            var acc = ""
            for part in url.path.split(separator: "/") {
                acc += "/" + part
                list.append(Crumb(title: String(part), url: r.url(acc), icon: acc == r.home ? "house" : nil))
            }
            return list
        }
        var list: [Crumb] = []
        var u = url.standardizedFileURL
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        for _ in 0..<256 {
            if let m = ArchiveStore.shared.mount(containing: u), m.root.path == u.path {
                list.append(Crumb(title: m.archive.lastPathComponent, url: u, icon: "archivebox"))
                u = m.archive.deletingLastPathComponent().standardizedFileURL
                continue
            }
            if u.path == "/" {
                list.append(Crumb(title: Self.rootName, url: u, icon: "internaldrive"))
                break
            }
            list.append(Crumb(title: u.lastPathComponent, url: u, icon: u.path == home ? "house" : nil))
            u = u.deletingLastPathComponent().standardizedFileURL
        }
        return list.reversed()
    }

    // MARK: Tabs

    private func snapshot() {
        tabs[tabIndex] = PaneTab(url: url, cursorName: current?.name, sortKey: sortKey, ascending: ascending,
                                 back: back, forward: forward, remote: remote)
    }

    private func show(_ t: PaneTab) {
        remote = t.remote
        url = t.url; sortKey = t.sortKey; ascending = t.ascending
        back = t.back; forward = t.forward
        marked = []; cursor = 0; items = []; allItems = []; dirSizes = [:]; filter = nil
        if remote == nil {
            // Ordner inzwischen weg: zum nächsten vorhandenen Elternordner
            while url.path != "/" && !fm.fileExists(atPath: url.path) { url = url.deletingLastPathComponent() }
        }
        reload(select: t.cursorName)
        watch()
        save()
    }

    func newTab() {
        snapshot()
        var t = tabs[tabIndex]
        t.back = []; t.forward = []
        tabs.insert(t, at: tabIndex + 1)
        tabIndex += 1
        back = []; forward = []
        save()
    }

    func selectTab(_ i: Int) {
        guard tabs.indices.contains(i), i != tabIndex else { return }
        snapshot()
        tabIndex = i
        show(tabs[i])
    }

    func cycleTab(_ delta: Int) { selectTab((tabIndex + delta + tabs.count) % tabs.count) }

    func closeTab(_ i: Int) {
        guard tabs.count > 1, tabs.indices.contains(i) else { return }
        snapshot()
        tabs.remove(at: i)
        if i < tabIndex { tabIndex -= 1 }
        else if i == tabIndex { tabIndex = min(i, tabs.count - 1); show(tabs[tabIndex]) }
        save()
    }

    /// Server-Tabs werden nicht gespeichert – beim nächsten Start steht dort der letzte lokale Ordner
    private func save() {
        let store = ArchiveStore.shared
        func local(_ u: URL) -> String { u.isFileURL ? store.realFolder(u).path : store.realFolder(lastLocal).path }
        var paths = tabs.map { local($0.url) }
        paths[tabIndex] = local(url)
        UserDefaults.standard.set(paths, forKey: "tabs\(index)")
        UserDefaults.standard.set(tabIndex, forKey: "tab\(index)")
        UserDefaults.standard.set(paths[tabIndex], forKey: "pane\(index)")
    }

    var current: FileItem? { items.indices.contains(cursor) ? items[cursor] : nil }

    /// Markierte Einträge – oder, falls keine markiert, der Eintrag unter dem Cursor (wie im Total Commander)
    func targets() -> [URL] { targetItems().map(\.url) }

    func targetItems() -> [FileItem] {
        if !marked.isEmpty { return items.filter { marked.contains($0.url) } }
        if let c = current, !c.isParent { return [c] }
        return []
    }

    // MARK: Laden & Sortieren

    func reload(select name: String? = nil) {
        if remote != nil { loadRemote(url, select: name ?? current?.name); return }
        let keep = name ?? current?.name
        let keys: [URLResourceKey] = [.isPackageKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey,
                                      .isSymbolicLinkKey, .isHiddenKey, .tagNamesKey]
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !showHidden { opts.insert(.skipsHiddenFiles) }
        var list: [FileItem] = []
        error = nil
        let real = url.resolvingSymlinksInPath()
        do {
            // Symbolisch verlinkte Ordner auflisten, aber unter dem gewählten Pfad anzeigen
            let urls = try fm.contentsOfDirectory(at: real, includingPropertiesForKeys: keys, options: opts)
            list = urls.map { r in
                let u = url.appendingPathComponent(r.lastPathComponent)
                let v = try? r.resourceValues(forKeys: Set(keys))
                var isDir: ObjCBool = false
                fm.fileExists(atPath: u.path, isDirectory: &isDir)
                var st = stat()
                let mode = lstat(r.path, &st) == 0 ? UInt16(st.st_mode & 0o777) : 0
                return FileItem(url: u, name: u.lastPathComponent, isDir: isDir.boolValue,
                                isPackage: v?.isPackage ?? false,
                                size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate,
                                isParent: false,
                                isSymlink: v?.isSymbolicLink ?? false,
                                isHidden: (v?.isHidden ?? false) || u.lastPathComponent.hasPrefix("."),
                                created: v?.creationDate, mode: mode, tags: v?.tagNames ?? [])
            }
        } catch {
            self.error = error.localizedDescription
        }
        list.sort(by: comparator)
        if url.path != "/" {
            list.insert(FileItem(url: url.deletingLastPathComponent(), name: "..", isDir: true, isPackage: false,
                                 size: 0, modified: nil, isParent: true), at: 0)
        }
        present(list, keep: keep)
        let v = try? real.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        if let free = v?.volumeAvailableCapacityForImportantUsage, let total = v?.volumeTotalCapacity, total > 0 {
            volume = VolumeInfo(free: free, total: Int64(total))
        } else { volume = nil }
        refreshGit()
    }

    private func present(_ list: [FileItem], keep: String?) {
        allItems = list
        items = filtered(list)
        let present = Set(list.map(\.url))
        marked = marked.filter { present.contains($0) }
        if let keep, let i = items.firstIndex(where: { $0.name == keep }) { cursor = i }
        else { cursor = min(cursor, max(items.count - 1, 0)) }
    }

    private func filtered(_ list: [FileItem]) -> [FileItem] {
        guard let f = filter, !f.isEmpty else { return list }
        return list.filter { $0.isParent || Search.matches($0.name, pattern: f) }
    }

    private func applyFilter() {
        let keep = current.flatMap { $0.isParent ? nil : $0.name }   // „..“ passt immer – dann lieber erster Treffer
        items = filtered(allItems)
        if let keep, let i = items.firstIndex(where: { $0.name == keep }) { cursor = i }
        else { cursor = items.firstIndex(where: { !$0.isParent }) ?? 0 }
    }

    private func comparator(_ a: FileItem, _ b: FileItem) -> Bool {
        if a.isDir != b.isDir { return a.isDir }   // Ordner immer zuerst
        let r: ComparisonResult
        func dates(_ x: Date?, _ y: Date?) -> ComparisonResult {
            let x = x ?? .distantPast, y = y ?? .distantPast
            return x == y ? a.name.localizedStandardCompare(b.name) : (x < y ? .orderedAscending : .orderedDescending)
        }
        switch sortKey {
        case .name: r = a.name.localizedStandardCompare(b.name)
        case .ext:
            let c = a.ext.compare(b.ext)
            r = c == .orderedSame ? a.name.localizedStandardCompare(b.name) : c
        case .size:
            let x = sortSize(a), y = sortSize(b)
            r = x == y ? a.name.localizedStandardCompare(b.name) : (x < y ? .orderedAscending : .orderedDescending)
        case .date: r = dates(a.modified, b.modified)
        case .created: r = dates(a.created, b.created)
        }
        return ascending ? r == .orderedAscending : r == .orderedDescending
    }

    private func sortSize(_ i: FileItem) -> Int64 { i.isDir ? max(dirSizes[i.url] ?? 0, 0) : i.size }

    /// Sortiert die vorhandene Liste neu (ohne erneutes Laden – wichtig für Server)
    func sort(by key: SortKey) {
        if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = true }
        let keep = current?.name
        var list = allItems.filter { !$0.isParent }
        list.sort(by: comparator)
        if let p = allItems.first(where: \.isParent) { list.insert(p, at: 0) }
        present(list, keep: keep)
    }

    // MARK: Git

    private func refreshGit() {
        gitTask?.cancel()
        guard remote == nil, !isArchive, Git.available else { git = nil; gitStates = [:]; return }
        let dir = url.resolvingSymlinksInPath()
        let names = allItems.filter { !$0.isParent }.map { ($0.name, $0.isDir) }
        let from = url
        gitTask = Task {
            let r = await Task.detached { Git.info(for: dir, items: names) }.value
            guard !Task.isCancelled, url == from else { return }
            git = r?.info
            gitStates = r?.states ?? [:]
        }
    }

    // MARK: Ordner beobachten

    /// Änderungen von außen (Finder, Terminal …) erscheinen sofort
    private func watch() {
        watcher?.cancel(); watcher = nil
        guard remote == nil else { return }
        let fd = Darwin.open(url.resolvingSymlinksInPath().path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                                                            eventMask: [.write, .delete, .rename, .link],
                                                            queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleReload() } }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.reloadFromWatcher() } }
        pendingReload = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    private func reloadFromWatcher() {
        guard busy == nil, remote == nil else { return }
        if fm.fileExists(atPath: url.path) { reload(); return }
        // Ordner gelöscht, umbenannt oder Laufwerk ausgeworfen
        var u = url
        while u.path != "/" && !fm.fileExists(atPath: u.path) { u = u.deletingLastPathComponent() }
        navigate(to: u, record: false)
    }

    // MARK: Server

    /// Verbindet das Panel mit einem Server und öffnet dort `path`
    func attach(_ connection: SFTPConnection, path: String) {
        let from = url
        let previous = remote
        remote = connection
        loadRemote(connection.url(path), select: nil, onFailure: { [weak self] in self?.remote = previous }) { [weak self] in
            guard let self else { return }
            if from != url { back.append(from); forward = [] }
            afterNavigation()
        }
    }

    /// Lädt einen Serverordner im Hintergrund; erst bei Erfolg wechselt das Panel dorthin
    private func loadRemote(_ target: URL, select name: String?, onFailure: (() -> Void)? = nil,
                            onSuccess: (() -> Void)? = nil) {
        guard let r = remote, r.owns(target) else { onFailure?(); return }
        loadToken += 1
        let token = loadToken
        busy = "Lade \(target.path) …"
        let (path, hidden) = (target.path, showHidden)
        Task {
            let result = await Task.detached { Result { try r.list(path) } }.value
            guard token == loadToken else { return }
            busy = nil
            switch result {
            case .success(let entries):
                let keep = name ?? (target == url ? current?.name : nil)
                url = target
                var list = entries.filter { hidden || !$0.name.hasPrefix(".") }.map { e in
                    FileItem(url: r.url(SFTPConnection.join(path, e.name)), name: e.name, isDir: e.isDir,
                             isPackage: false, size: e.size, modified: e.modified, isParent: false,
                             isSymlink: e.isLink, isHidden: e.name.hasPrefix("."), mode: e.mode)
                }
                list.sort(by: comparator)
                if path != "/" {
                    list.insert(FileItem(url: r.url((path as NSString).deletingLastPathComponent), name: "..",
                                         isDir: true, isPackage: false, size: 0, modified: nil, isParent: true), at: 0)
                }
                error = nil
                volume = nil
                git = nil; gitStates = [:]
                present(list, keep: keep)
                onSuccess?()
            case .failure(let e):
                error = e.localizedDescription
                NSSound.beep()
                onFailure?()
            }
        }
    }

    private func openRemoteFile(_ item: FileItem) {
        guard let r = remote else { return }
        busy = "Lade „\(item.name)“ …"
        let path = item.url.path
        Task {
            let res = await Task.detached { Result { try r.downloadToTemp(path) } }.value
            busy = nil
            switch res {
            case .success(let local): NSWorkspace.shared.open(local)
            case .failure(let e): Dialogs.error("Öffnen fehlgeschlagen", e.localizedDescription)
            }
        }
    }

    /// Verbindung im Panel beenden und zum letzten lokalen Ordner zurück
    func detach() {
        guard remote != nil else { return }
        navigate(to: lastLocal)
    }

    // MARK: Navigation

    private func afterNavigation() {
        marked = []
        dirSizes = [:]
        editingPath = false
        filter = nil
        watch()
        tabs[tabIndex].url = url
        tabs[tabIndex].remote = remote
        save()
    }

    @discardableResult
    func navigate(to newURL: URL, select name: String? = nil, record: Bool = true) -> Bool {
        if !newURL.isFileURL {
            // Serverpfad: über die bestehende Verbindung (auch aus dem Verlauf)
            guard let r = remote?.owns(newURL) == true ? remote : SFTPRegistry.shared.connection(for: newURL) else { return false }
            let from = url, previous = remote
            remote = r
            loadRemote(newURL, select: name, onFailure: { [weak self] in self?.remote = previous }) { [weak self] in
                guard let self else { return }
                if record && from != newURL { back.append(from); if back.count > 100 { back.removeFirst() }; forward = [] }
                afterNavigation()
            }
            return true
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: newURL.path, isDirectory: &isDir), isDir.boolValue else { return false }
        var target = newURL.standardizedFileURL
        // Links aus einem Archiv heraus führen ins echte Dateisystem
        if let m = ArchiveStore.shared.mount(containing: target),
           !target.resolvingSymlinksInPath().path.hasPrefix(m.root.resolvingSymlinksInPath().path) {
            target = target.resolvingSymlinksInPath()
        }
        if record && target != url {
            back.append(url)
            if back.count > 100 { back.removeFirst() }
            forward = []
        }
        loadToken += 1          // laufendes Laden vom Server verwerfen
        busy = nil
        remote = nil
        url = target
        lastLocal = target
        cursor = 0
        filter = nil
        reload(select: name)
        afterNavigation()
        return true
    }

    func goBack() {
        while let u = back.popLast() {
            let from = url
            if navigate(to: u, select: from.lastPathComponent, record: false) { forward.append(from); return }
        }
    }

    func goForward() {
        while let u = forward.popLast() {
            let from = url
            if navigate(to: u, record: false) { back.append(from); return }
        }
    }

    func goUp() {
        guard url.path != "/" else { return }
        if remote == nil, let m = ArchiveStore.shared.mount(containing: url), m.root.path == url.path {
            navigate(to: m.archive.deletingLastPathComponent(), select: m.archive.lastPathComponent)
        } else {
            navigate(to: url.deletingLastPathComponent(), select: url.lastPathComponent)
        }
    }

    func open() {
        guard let c = current else { return }
        if c.isParent { goUp() }
        else if remote != nil {
            if c.isDir || c.isSymlink { navigate(to: c.url) } else { openRemoteFile(c) }
        }
        else if c.isEnterable { navigate(to: c.url) }
        else if !c.isDir && ArchiveStore.isArchive(c.name) { openArchive(c.url) }
        else { NSWorkspace.shared.open(c.url) }
    }

    private func openArchive(_ archive: URL) {
        guard busy == nil else { return }
        busy = "Entpacke „\(archive.lastPathComponent)“ …"
        let (from, tab) = (url, tabIndex)
        Task {
            do {
                let root = try await ArchiveStore.shared.open(archive)
                busy = nil
                if url == from && tabIndex == tab { navigate(to: root) }
            } catch {
                busy = nil
                Dialogs.error("Archiv konnte nicht geöffnet werden", error.localizedDescription)
            }
        }
    }

    // MARK: Ordnergrößen

    func computeSize(_ item: FileItem) {
        guard remote == nil, item.isDir, !item.isParent, dirSizes[item.url] == nil else { return }
        dirSizes[item.url] = -1
        let (u, from) = (item.url, url)
        Task {
            let size = await Task.detached { AppModel.folderSize(u) }.value
            if url == from { dirSizes[u] = size }
        }
    }

    // MARK: Cursor & Markierung

    func move(_ delta: Int, extendMark: Bool = false) {
        guard !items.isEmpty else { return }
        if extendMark, let c = current, !c.isParent { toggleMark(c) }
        cursor = min(max(cursor + delta, 0), items.count - 1)
    }

    func toggleMark(_ item: FileItem) {
        guard !item.isParent else { return }
        if marked.contains(item.url) { marked.remove(item.url) } else { marked.insert(item.url) }
    }

    func markAll() { marked = Set(items.filter { !$0.isParent }.map(\.url)) }

    /// ⇧-Klick: alles zwischen Cursor und Ziel markieren
    func markRange(to i: Int) {
        guard items.indices.contains(i) else { return }
        let r = min(cursor, i)...max(cursor, i)
        marked.formUnion(items[r].filter { !$0.isParent }.map(\.url))
    }

    /// Gruppe markieren/abwählen, z. B. „*.jpg;*.png“
    func selectPattern(_ pattern: String, select: Bool) {
        let hits = items.filter { !$0.isParent && Search.matches($0.name, pattern: pattern) }.map(\.url)
        if select { marked.formUnion(hits) } else { marked.subtract(hits) }
    }

    func invertMarks() {
        marked = Set(items.filter { !$0.isParent && !marked.contains($0.url) }.map(\.url))
    }

    func select(name: String) {
        if let i = items.firstIndex(where: { $0.name == name }) { cursor = i }
    }

    /// Schnellsuche: Tippen springt zum ersten passenden Namen
    func quickSearch(_ s: String) {
        let now = Date()
        if now.timeIntervalSince(lastKey) > 1 { searchBuffer = "" }
        lastKey = now
        searchBuffer += s.lowercased()
        if let i = items.firstIndex(where: { !$0.isParent && $0.name.lowercased().hasPrefix(searchBuffer) }) {
            cursor = i
        }
    }

    // MARK: Fußzeile

    var footer: String {
        if let busy { return busy }
        if let error { return "⚠︎ " + error }
        let files = items.filter { !$0.isParent }
        func size(_ l: [FileItem]) -> Int64 { l.reduce(Int64(0)) { $0 + sortSize($1) } }
        if !marked.isEmpty {
            let sel = files.filter { marked.contains($0.url) }
            return "\(sel.count) von \(files.count) markiert · \(Fmt.bytes(size(sel)))"
        }
        var s = "\(files.count) Objekte · \(Fmt.bytes(size(files)))"
        if let f = filter { s += " · Filter „\(f)“ (\(allItems.count - (allItems.first?.isParent == true ? 1 : 0)) gesamt)" }
        if let remote { s += " · \(remote.host.title)" }
        return isArchive ? s + " · Archiv (nur lesen)" : s
    }
}
