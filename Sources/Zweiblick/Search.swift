import Foundation

struct SearchQuery: Sendable {
    var root: URL
    var pattern = ""
    var text = ""
    var recursive = true
    var includeHidden = false
}

enum Search {
    static let limit = 5000
    static let maxContentSize = 50_000_000

    /// "*.txt;bild?" – ohne Platzhalter genügt ein Teil des Namens
    static func matches(_ name: String, pattern: String) -> Bool {
        let n = name.precomposedStringWithCanonicalMapping.lowercased()
        let parts = pattern.precomposedStringWithCanonicalMapping.lowercased()
            .split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.isEmpty { return true }
        return parts.contains { p in
            let glob = p.contains("*") || p.contains("?") ? p : "*\(p)*"
            return fnmatch(glob, n, 0) == 0
        }
    }

    static func run(_ q: SearchQuery, found: (URL) -> Void) {
        var opts: FileManager.DirectoryEnumerationOptions = [.producesRelativePathURLs]
        if !q.includeHidden { opts.insert(.skipsHiddenFiles) }
        if !q.recursive { opts.insert(.skipsSubdirectoryDescendants) }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: q.root.resolvingSymlinksInPath(),
                                                     includingPropertiesForKeys: keys, options: opts) else { return }
        var count = 0
        while count < limit, !Task.isCancelled, let u = e.nextObject() as? URL {
            guard matches(u.lastPathComponent, pattern: q.pattern) else { continue }
            if !q.text.isEmpty {
                let v = try? u.resourceValues(forKeys: Set(keys))
                guard v?.isRegularFile == true, (v?.fileSize ?? 0) <= maxContentSize,
                      let data = try? Data(contentsOf: u, options: .mappedIfSafe),
                      String(decoding: data, as: UTF8.self).range(of: q.text, options: .caseInsensitive) != nil
                else { continue }
            }
            count += 1
            // unter dem gewählten Pfad melden (nicht /private/…), damit Archive erkannt bleiben
            found(URL(fileURLWithPath: q.root.path + "/" + u.relativePath))
        }
    }
}
