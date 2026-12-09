import Foundation

/// Archive werden beim Betreten in einen temporären Ordner entpackt und dort nur lesend angezeigt.
struct ArchiveMount: Sendable {
    let archive: URL   // das Archiv selbst
    let root: URL      // entpackter Inhalt
    let stamp: Date?
}

@MainActor
final class ArchiveStore {
    static let shared = ArchiveStore()
    private(set) var mounts: [ArchiveMount] = []
    private let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("MacCommander-\(ProcessInfo.processInfo.processIdentifier)")

    nonisolated static func isArchive(_ name: String) -> Bool {
        let n = name.lowercased()
        return [".zip", ".jar", ".tar", ".tgz", ".tbz", ".tbz2", ".txz", ".tar.gz", ".tar.bz2", ".tar.xz", ".7z"]
            .contains { n.hasSuffix($0) }
    }

    func mount(containing url: URL) -> ArchiveMount? {
        let p = url.standardizedFileURL.path
        // längster Treffer zuerst (Archiv im Archiv)
        return mounts.reversed().first { p == $0.root.path || p.hasPrefix($0.root.path + "/") }
    }

    /// Anzeigepfad: Archivpfad statt temporärem Ordner
    func displayPath(_ url: URL) -> String {
        guard let m = mount(containing: url) else { return url.path }
        return displayPath(m.archive) + url.standardizedFileURL.path.dropFirst(m.root.path.count)
    }

    /// Nächster echter Ordner (zum Speichern zwischen Programmstarts)
    func realFolder(_ url: URL) -> URL {
        guard let m = mount(containing: url) else { return url }
        return realFolder(m.archive.deletingLastPathComponent())
    }

    func open(_ archive: URL) async throws -> URL {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: archive.path))?[.modificationDate] as? Date
        if let m = mounts.first(where: { $0.archive == archive && $0.stamp == stamp }),
           FileManager.default.fileExists(atPath: m.root.path) { return m.root }
        let dir = base.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do { try await Task.detached { try Self.extract(archive, to: dir) }.value }
        catch { try? FileManager.default.removeItem(at: dir); throw error }
        let root = dir.standardizedFileURL
        mounts.append(ArchiveMount(archive: archive, root: root, stamp: stamp))
        return root
    }

    nonisolated static func extract(_ archive: URL, to dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")   // bsdtar: liest auch zip und 7z
        p.arguments = ["-xf", archive.path, "-C", dir.path]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"                            // sonst scheitern Umlaute
        p.environment = env
        p.standardInput = FileHandle.nullDevice                  // nie auf ein Passwort warten
        let err = Pipe()
        p.standardError = err
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw NSError(domain: "Archive", code: Int(p.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: String(decoding: data.prefix(600), as: UTF8.self)])
        }
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: base)
        mounts = []
    }
}
