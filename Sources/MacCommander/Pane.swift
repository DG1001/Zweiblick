import Foundation
import AppKit

struct PaneTab {
    var url: URL
    var cursorName: String?
    var sortKey: SortKey = .name
    var ascending = true
    var back: [URL] = []
    var forward: [URL] = []
    var title: String { url.path == "/" ? "/" : url.lastPathComponent }
}

/// Ein Glied der Pfadleiste
struct Crumb: Identifiable {
    let title: String
    let url: URL
    let icon: String?
    var id: String { url.path }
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

    private var searchBuffer = ""
    private var lastKey = Date.distantPast
    private let fm = FileManager.default
    private var watcher: DispatchSourceFileSystemObject?
    private var pendingReload: DispatchWorkItem?

    private static let rootName: String =
        (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "/"

    init(index: Int, url: URL) {
        self.index = index
        self.url = url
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

    var isArchive: Bool { ArchiveStore.shared.mount(containing: url) != nil }
    var displayPath: String { ArchiveStore.shared.displayPath(url) }
    var title: String { crumbs.last?.title ?? "/" }

    /// Pfadleiste – Archive erscheinen als ein Glied mit ihrem Dateinamen
    var crumbs: [Crumb] {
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
                                 back: back, forward: forward)
    }

    private func show(_ t: PaneTab) {
        url = t.url; sortKey = t.sortKey; ascending = t.ascending
        back = t.back; forward = t.forward
        marked = []; cursor = 0; items = []; dirSizes = [:]
        // Ordner inzwischen weg: zum nächsten vorhandenen Elternordner
        while url.path != "/" && !fm.fileExists(atPath: url.path) { url = url.deletingLastPathComponent() }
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

    private func save() {
        let store = ArchiveStore.shared
        var paths = tabs.map { store.realFolder($0.url).path }
        paths[tabIndex] = store.realFolder(url).path
        UserDefaults.standard.set(paths, forKey: "tabs\(index)")
        UserDefaults.standard.set(tabIndex, forKey: "tab\(index)")
        UserDefaults.standard.set(paths[tabIndex], forKey: "pane\(index)")
    }

    var current: FileItem? { items.indices.contains(cursor) ? items[cursor] : nil }

    /// Markierte Einträge – oder, falls keine markiert, der Eintrag unter dem Cursor (wie im Total Commander)
    func targets() -> [URL] {
        if !marked.isEmpty { return items.filter { marked.contains($0.url) }.map(\.url) }
        if let c = current, !c.isParent { return [c.url] }
        return []
    }

    // MARK: Laden & Sortieren

    func reload(select name: String? = nil) {
        let keep = name ?? current?.name
        let keys: [URLResourceKey] = [.isPackageKey, .fileSizeKey, .contentModificationDateKey,
                                      .isSymbolicLinkKey, .isHiddenKey]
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
                return FileItem(url: u, name: u.lastPathComponent, isDir: isDir.boolValue,
                                isPackage: v?.isPackage ?? false,
                                size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate,
                                isParent: false,
                                isSymlink: v?.isSymbolicLink ?? false,
                                isHidden: (v?.isHidden ?? false) || u.lastPathComponent.hasPrefix("."))
            }
        } catch {
            self.error = error.localizedDescription
        }
        list.sort(by: comparator)
        if url.path != "/" {
            list.insert(FileItem(url: url.deletingLastPathComponent(), name: "..", isDir: true, isPackage: false,
                                 size: 0, modified: nil, isParent: true), at: 0)
        }
        items = list
        let present = Set(list.map(\.url))
        marked = marked.filter { present.contains($0) }
        if let keep, let i = items.firstIndex(where: { $0.name == keep }) { cursor = i }
        else { cursor = min(cursor, max(items.count - 1, 0)) }
        let v = try? real.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        if let free = v?.volumeAvailableCapacityForImportantUsage, let total = v?.volumeTotalCapacity, total > 0 {
            volume = VolumeInfo(free: free, total: Int64(total))
        } else { volume = nil }
    }

    private func comparator(_ a: FileItem, _ b: FileItem) -> Bool {
        if a.isDir != b.isDir { return a.isDir }   // Ordner immer zuerst
        let r: ComparisonResult
        switch sortKey {
        case .name: r = a.name.localizedStandardCompare(b.name)
        case .ext:
            let c = a.ext.compare(b.ext)
            r = c == .orderedSame ? a.name.localizedStandardCompare(b.name) : c
        case .size:
            let x = sortSize(a), y = sortSize(b)
            r = x == y ? a.name.localizedStandardCompare(b.name) : (x < y ? .orderedAscending : .orderedDescending)
        case .date:
            let x = a.modified ?? .distantPast, y = b.modified ?? .distantPast
            r = x == y ? a.name.localizedStandardCompare(b.name) : (x < y ? .orderedAscending : .orderedDescending)
        }
        return ascending ? r == .orderedAscending : r == .orderedDescending
    }

    private func sortSize(_ i: FileItem) -> Int64 { i.isDir ? max(dirSizes[i.url] ?? 0, 0) : i.size }

    func sort(by key: SortKey) {
        if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = true }
        reload()
    }

    // MARK: Ordner beobachten

    /// Änderungen von außen (Finder, Terminal …) erscheinen sofort
    private func watch() {
        watcher?.cancel(); watcher = nil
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
        guard busy == nil else { return }
        if fm.fileExists(atPath: url.path) { reload(); return }
        // Ordner gelöscht, umbenannt oder Laufwerk ausgeworfen
        var u = url
        while u.path != "/" && !fm.fileExists(atPath: u.path) { u = u.deletingLastPathComponent() }
        navigate(to: u, record: false)
    }

    // MARK: Navigation

    @discardableResult
    func navigate(to newURL: URL, select name: String? = nil, record: Bool = true) -> Bool {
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
        url = target
        marked = []
        dirSizes = [:]
        cursor = 0
        editingPath = false
        reload(select: name)
        watch()
        tabs[tabIndex].url = url
        save()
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
        if let m = ArchiveStore.shared.mount(containing: url), m.root.path == url.path {
            navigate(to: m.archive.deletingLastPathComponent(), select: m.archive.lastPathComponent)
        } else {
            navigate(to: url.deletingLastPathComponent(), select: url.lastPathComponent)
        }
    }

    func open() {
        guard let c = current else { return }
        if c.isParent { goUp() }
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
        guard item.isDir, !item.isParent, dirSizes[item.url] == nil else { return }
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
        let s = "\(files.count) Objekte · \(Fmt.bytes(size(files)))"
        return isArchive ? s + " · Archiv (nur lesen)" : s
    }
}
