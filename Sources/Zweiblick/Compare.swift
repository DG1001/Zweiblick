import Foundation

struct DirDiff: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable {
        case onlyLeft = "nur links", onlyRight = "nur rechts"
        case newerLeft = "links neuer", newerRight = "rechts neuer", different = "verschieden"
    }
    let path: String   // relativ zu beiden Wurzeln
    let kind: Kind
    let isDir: Bool
    var id: String { path }
}

enum Compare {
    static func run(_ left: URL, _ right: URL, recursive: Bool, byContent: Bool, includeHidden: Bool) throws -> [DirDiff] {
        var out: [DirDiff] = []
        let fm = FileManager.default
        func list(_ u: URL) throws -> [String] {
            try fm.contentsOfDirectory(atPath: u.resolvingSymlinksInPath().path)
                .filter { includeHidden || !$0.hasPrefix(".") }
        }
        func walk(_ l: URL, _ r: URL, _ prefix: String) throws {
            try Task.checkCancellation()
            let a = Set(try list(l)), b = Set(try list(r))
            for name in a.union(b).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let x = l.appendingPathComponent(name), y = r.appendingPathComponent(name)
                // attributesOfItem folgt symbolischen Links nicht
                let ax = a.contains(name) ? try fm.attributesOfItem(atPath: x.path) : nil
                let ay = b.contains(name) ? try fm.attributesOfItem(atPath: y.path) : nil
                let tx = ax?[.type] as? FileAttributeType, ty = ay?[.type] as? FileAttributeType
                let path = prefix + name
                func add(_ k: DirDiff.Kind) { out.append(DirDiff(path: path, kind: k, isDir: (tx ?? ty) == .typeDirectory)) }
                if ax == nil { add(.onlyRight) }
                else if ay == nil { add(.onlyLeft) }
                else if tx != ty { add(.different) }
                else if tx == .typeDirectory { if recursive { try walk(x, y, path + "/") } }
                else if tx == .typeSymbolicLink {
                    if (try? fm.destinationOfSymbolicLink(atPath: x.path)) != (try? fm.destinationOfSymbolicLink(atPath: y.path)) {
                        add(.different)
                    }
                } else {
                    let sx = ax?[.size] as? Int64 ?? 0, sy = ay?[.size] as? Int64 ?? 0
                    let dx = ax?[.modificationDate] as? Date ?? .distantPast
                    let dy = ay?[.modificationDate] as? Date ?? .distantPast
                    let sameTime = abs(dx.timeIntervalSince(dy)) <= 2   // FAT-Genauigkeit
                    let equal = sx == sy && (byContent ? fm.contentsEqual(atPath: x.path, andPath: y.path) : sameTime)
                    if !equal { add(sameTime ? .different : (dx > dy ? .newerLeft : .newerRight)) }
                }
            }
        }
        try walk(left, right, "")
        return out
    }

    /// Namen, die in einem Panel markiert werden. Ordner, die es beidseits gibt, bleiben unmarkiert,
    /// damit F5 nie einen ganzen Zielordner ersetzt.
    static func marks(_ diffs: [DirDiff], left: Bool) -> Set<String> {
        let wanted: [DirDiff.Kind] = left ? [.onlyLeft, .newerLeft, .different] : [.onlyRight, .newerRight, .different]
        return Set(diffs.filter { !$0.path.contains("/") && wanted.contains($0.kind) && !($0.isDir && $0.kind == .different) }
            .map(\.path))
    }
}
