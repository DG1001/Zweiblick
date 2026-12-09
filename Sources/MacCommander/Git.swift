import Foundation

enum GitState: String {
    case modified = "M", added = "A", deleted = "D", renamed = "R", untracked = "?", conflict = "U"
    var label: String {
        switch self {
        case .modified: "geändert"
        case .added: "neu im Index"
        case .deleted: "gelöscht"
        case .renamed: "umbenannt"
        case .untracked: "nicht versioniert"
        case .conflict: "Konflikt"
        }
    }
    /// Für Ordner: der „wichtigste“ Zustand darin
    var weight: Int {
        switch self {
        case .conflict: 5
        case .modified, .deleted, .renamed: 4
        case .added: 3
        case .untracked: 2
        }
    }
}

struct GitInfo: Equatable {
    let root: URL
    let branch: String
    let ahead: Int
    let behind: Int
    let changes: Int
}

enum Git {
    /// Nur nutzen, wenn Entwicklerwerkzeuge da sind – sonst würde /usr/bin/git einen Installationsdialog zeigen
    static let available: Bool = {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }()

    static func root(for dir: URL) -> URL? {
        var u = dir.standardizedFileURL
        let fm = FileManager.default
        for _ in 0..<128 {
            if fm.fileExists(atPath: u.appendingPathComponent(".git").path) { return u }
            if u.path == "/" { return nil }
            u = u.deletingLastPathComponent()
        }
        return nil
    }

    /// Zustand des Repos und je Eintrag des Ordners (Ordner: zusammengefasst)
    static func info(for dir: URL, items: [(name: String, isDir: Bool)]) -> (info: GitInfo, states: [String: GitState])? {
        guard available, let root = root(for: dir) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", root.path, "status", "--porcelain=v1", "-b", "-z", "--untracked-files=normal"]
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"   // kein index.lock – stört sonst parallele git-Befehle
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        let parsed = parse(data)
        // Pfad des Ordners relativ zum Repo
        let rootPath = root.resolvingSymlinksInPath().path
        let dirPath = dir.resolvingSymlinksInPath().path
        let rel = dirPath == rootPath ? "" : String(dirPath.dropFirst(rootPath.count + 1)) + "/"
        var states: [String: GitState] = [:]
        for (name, isDir) in items {
            let path = rel + name
            if let s = parsed.files[path] { states[name] = s; continue }
            if isDir {
                let prefix = path + "/"
                if let s = parsed.files[prefix] { states[name] = s; continue }      // ganzer Ordner unversioniert
                var best: GitState?
                for (k, s) in parsed.files where k.hasPrefix(prefix) && s.weight > (best?.weight ?? 0) { best = s }
                if let best { states[name] = best == .untracked ? .untracked : (best == .conflict ? .conflict : .modified) }
            }
        }
        let info = GitInfo(root: root, branch: parsed.branch, ahead: parsed.ahead, behind: parsed.behind,
                           changes: parsed.files.count)
        return (info, states)
    }

    static func parse(_ data: Data) -> (branch: String, ahead: Int, behind: Int, files: [String: GitState]) {
        let parts = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        var branch = "", ahead = 0, behind = 0
        var files: [String: GitState] = [:]
        var i = 0
        while i < parts.count {
            let e = parts[i]; i += 1
            if e.hasPrefix("## ") {
                // „## main...origin/main [ahead 1, behind 2]“ oder „## No commits yet on main“
                var head = String(e.dropFirst(3))
                if let r = head.range(of: " [") {
                    let tail = head[r.upperBound...]
                    for item in tail.dropLast().split(separator: ",") {
                        let w = item.trimmingCharacters(in: .whitespaces).split(separator: " ")
                        if w.count == 2, let n = Int(w[1]) { if w[0] == "ahead" { ahead = n } else if w[0] == "behind" { behind = n } }
                    }
                    head = String(head[..<r.lowerBound])
                }
                if head.hasPrefix("No commits yet on ") { head = String(head.dropFirst("No commits yet on ".count)) }
                branch = head.components(separatedBy: "...").first ?? head
                continue
            }
            guard e.count > 3 else { continue }
            let x = e[e.startIndex], y = e[e.index(after: e.startIndex)]
            let path = String(e.dropFirst(3))
            let state: GitState
            if x == "?" { state = .untracked }
            else if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") { state = .conflict }
            else if x == "R" || x == "C" { state = .renamed; i += 1 }          // danach folgt der alte Name
            else if x == "A" { state = .added }
            else if x == "D" || y == "D" { state = .deleted }
            else { state = .modified }
            files[path] = state
        }
        return (branch, ahead, behind, files)
    }
}
