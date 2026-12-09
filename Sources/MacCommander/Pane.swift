import Foundation
import AppKit

struct PaneTab {
    var url: URL
    var cursorName: String?
    var sortKey: SortKey = .name
    var ascending = true
    var title: String { url.path == "/" ? "/" : url.lastPathComponent }
}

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

    private var searchBuffer = ""
    private var lastKey = Date.distantPast
    private let fm = FileManager.default

    init(index: Int, url: URL) {
        self.index = index
        self.url = url
        tabs = [PaneTab(url: url)]
        reload()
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

    // MARK: Tabs

    private func snapshot() {
        tabs[tabIndex] = PaneTab(url: url, cursorName: current?.name, sortKey: sortKey, ascending: ascending)
    }

    private func show(_ t: PaneTab) {
        url = t.url; sortKey = t.sortKey; ascending = t.ascending
        marked = []; cursor = 0; items = []
        // Ordner inzwischen weg: zum nächsten vorhandenen Elternordner
        while url.path != "/" && !fm.fileExists(atPath: url.path) { url = url.deletingLastPathComponent() }
        reload(select: t.cursorName)
        save()
    }

    func newTab() {
        snapshot()
        tabs.insert(tabs[tabIndex], at: tabIndex + 1)
        tabIndex += 1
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
        let keys: [URLResourceKey] = [.isPackageKey, .fileSizeKey, .contentModificationDateKey]
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !showHidden { opts.insert(.skipsHiddenFiles) }
        var list: [FileItem] = []
        error = nil
        do {
            // Symbolisch verlinkte Ordner auflisten, aber unter dem gewählten Pfad anzeigen
            let urls = try fm.contentsOfDirectory(at: url.resolvingSymlinksInPath(),
                                                  includingPropertiesForKeys: keys, options: opts)
            list = urls.map { real in
                let u = url.appendingPathComponent(real.lastPathComponent)
                let v = try? u.resourceValues(forKeys: Set(keys))
                var isDir: ObjCBool = false
                fm.fileExists(atPath: u.path, isDirectory: &isDir)
                return FileItem(url: u, name: u.lastPathComponent, isDir: isDir.boolValue,
                                isPackage: v?.isPackage ?? false,
                                size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate,
                                isParent: false)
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
        marked = marked.filter { m in list.contains { $0.url == m } }
        if let keep, let i = items.firstIndex(where: { $0.name == keep }) { cursor = i }
        else { cursor = min(cursor, max(items.count - 1, 0)) }
    }

    private func comparator(_ a: FileItem, _ b: FileItem) -> Bool {
        if a.isDir != b.isDir { return a.isDir }   // Ordner immer zuerst
        let r: ComparisonResult
        switch sortKey {
        case .name: r = a.name.localizedStandardCompare(b.name)
        case .ext:
            let c = a.ext.compare(b.ext)
            r = c == .orderedSame ? a.name.localizedStandardCompare(b.name) : c
        case .size: r = a.size == b.size ? a.name.localizedStandardCompare(b.name)
            : (a.size < b.size ? .orderedAscending : .orderedDescending)
        case .date:
            let x = a.modified ?? .distantPast, y = b.modified ?? .distantPast
            r = x == y ? a.name.localizedStandardCompare(b.name) : (x < y ? .orderedAscending : .orderedDescending)
        }
        return ascending ? r == .orderedAscending : r == .orderedDescending
    }

    func sort(by key: SortKey) {
        if sortKey == key { ascending.toggle() } else { sortKey = key; ascending = true }
        reload()
    }

    // MARK: Navigation

    func navigate(to newURL: URL, select name: String? = nil) {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: newURL.path, isDirectory: &isDir), isDir.boolValue else { return }
        var target = newURL.standardizedFileURL
        // Links aus einem Archiv heraus führen ins echte Dateisystem
        if let m = ArchiveStore.shared.mount(containing: target),
           !target.resolvingSymlinksInPath().path.hasPrefix(m.root.resolvingSymlinksInPath().path) {
            target = target.resolvingSymlinksInPath()
        }
        url = target
        marked = []
        cursor = 0
        reload(select: name)
        tabs[tabIndex].url = url
        save()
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
        if let error { return error }
        let files = items.filter { !$0.isParent }
        if !marked.isEmpty {
            let sel = files.filter { marked.contains($0.url) }
            let size = sel.filter { !$0.isDir }.reduce(Int64(0)) { $0 + $1.size }
            return "\(sel.count) von \(files.count) markiert · \(Fmt.bytes(size))"
        }
        let size = files.filter { !$0.isDir }.reduce(Int64(0)) { $0 + $1.size }
        var s = "\(files.count) Objekte · \(Fmt.bytes(size))"
        if isArchive { return s + " · Archiv (nur lesen)" }
        if let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            s += " · \(Fmt.bytes(free)) frei"
        }
        return s
    }
}
