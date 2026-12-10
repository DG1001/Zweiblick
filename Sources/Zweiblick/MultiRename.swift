import Foundation

struct RenameRules: Sendable {
    enum Case: String, CaseIterable { case keep = "unverändert", lower = "klein", upper = "GROSS" }
    var nameMask = "[N]"
    var extMask = "[E]"
    var search = ""
    var replace = ""
    var start = 1
    var step = 1
    var digits = 1
    var letterCase = Case.keep
}

struct RenameEntry: Identifiable {
    let url: URL
    let newName: String
    var problem: String?
    var id: URL { url }
    var changed: Bool { newName != url.lastPathComponent }
}

enum MultiRename {
    /// Platzhalter: [N] Name, [E] Erweiterung, [C] Zähler
    static func newName(_ name: String, isDir: Bool, index: Int, rules r: RenameRules) -> String {
        let ns = name as NSString
        let ext = isDir ? "" : ns.pathExtension
        let base = ext.isEmpty ? name : ns.deletingPathExtension
        let number = String(r.start + index * r.step)
        let counter = String(repeating: "0", count: max(r.digits - number.count, 0)) + number
        func expand(_ mask: String) -> String {
            var out = "", rest = Substring(mask)
            let tokens = [("[N]", base), ("[E]", ext), ("[C]", counter)]
            while !rest.isEmpty {
                if let (t, v) = tokens.first(where: { rest.hasPrefix($0.0) }) {
                    out += v; rest = rest.dropFirst(t.count)
                } else { out.append(rest.removeFirst()) }
            }
            return out
        }
        let e = expand(r.extMask)
        var s = expand(r.nameMask) + (e.isEmpty ? "" : "." + e)
        if !r.search.isEmpty { s = s.replacingOccurrences(of: r.search, with: r.replace) }
        switch r.letterCase {
        case .keep: break
        case .lower: s = s.lowercased()
        case .upper: s = s.uppercased()
        }
        return s
    }

    static func plan(_ urls: [URL], rules: RenameRules) -> [RenameEntry] {
        let fm = FileManager.default
        var list = urls.enumerated().map { i, u in
            var dir: ObjCBool = false
            fm.fileExists(atPath: u.path, isDirectory: &dir)
            return RenameEntry(url: u, newName: newName(u.lastPathComponent, isDir: dir.boolValue, index: i, rules: rules))
        }
        func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
        let uses = Dictionary(list.map { (key($0.newName), 1) }, uniquingKeysWith: +)
        let sources = Set(urls.map { key($0.lastPathComponent) })
        for i in list.indices {
            let n = list[i].newName
            if n.isEmpty || n == "." || n == ".." || n.contains("/") { list[i].problem = "ungültiger Name" }
            else if uses[key(n)]! > 1 { list[i].problem = "Name doppelt" }
            else if !sources.contains(key(n)),
                    fm.fileExists(atPath: list[i].url.deletingLastPathComponent().appendingPathComponent(n).path) {
                list[i].problem = "existiert bereits"
            }
        }
        return list
    }

    /// Erst auf Zwischennamen, dann auf Zielnamen – so klappt auch Vertauschen. Bei Fehler wird zurückgenommen.
    static func apply(_ plan: [RenameEntry]) throws {
        let fm = FileManager.default
        var done: [(from: URL, to: URL)] = []
        func move(_ a: URL, _ b: URL) throws { try fm.moveItem(at: a, to: b); done.append((a, b)) }
        do {
            let items = plan.filter(\.changed).map { e in
                (e, e.url.deletingLastPathComponent().appendingPathComponent(".mc-\(UUID().uuidString)"))
            }
            for (e, tmp) in items { try move(e.url, tmp) }
            for (e, tmp) in items { try move(tmp, e.url.deletingLastPathComponent().appendingPathComponent(e.newName)) }
        } catch {
            for m in done.reversed() { try? fm.moveItem(at: m.to, to: m.from) }
            throw error
        }
    }
}
