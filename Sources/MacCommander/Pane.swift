import Foundation
import AppKit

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

    private var searchBuffer = ""
    private var lastKey = Date.distantPast
    private let fm = FileManager.default

    init(index: Int, url: URL) {
        self.index = index
        self.url = url
        reload()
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
            let urls = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: opts)
            list = urls.map { u in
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
        url = newURL.standardizedFileURL
        marked = []
        cursor = 0
        reload(select: name)
        UserDefaults.standard.set(url.path, forKey: "pane\(index)")
    }

    func goUp() {
        guard url.path != "/" else { return }
        navigate(to: url.deletingLastPathComponent(), select: url.lastPathComponent)
    }

    func open() {
        guard let c = current else { return }
        if c.isParent { goUp() }
        else if c.isEnterable { navigate(to: c.url) }
        else { NSWorkspace.shared.open(c.url) }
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
        if let error { return error }
        let files = items.filter { !$0.isParent }
        if !marked.isEmpty {
            let sel = files.filter { marked.contains($0.url) }
            let size = sel.filter { !$0.isDir }.reduce(Int64(0)) { $0 + $1.size }
            return "\(sel.count) von \(files.count) markiert · \(Fmt.bytes(size))"
        }
        let size = files.filter { !$0.isDir }.reduce(Int64(0)) { $0 + $1.size }
        var s = "\(files.count) Objekte · \(Fmt.bytes(size))"
        if let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage {
            s += " · \(Fmt.bytes(free)) frei"
        }
        return s
    }
}
