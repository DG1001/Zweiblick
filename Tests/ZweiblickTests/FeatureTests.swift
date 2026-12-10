import XCTest
@testable import Zweiblick

final class FeatureTests: XCTestCase {
    var dir: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.appendingPathComponent("mc-feat-\(UUID().uuidString)").resolvingSymlinksInPath()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: dir) }

    @discardableResult
    func write(_ path: String, _ s: String) throws -> URL {
        let u = dir.appendingPathComponent(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: u, atomically: true, encoding: .utf8)
        return u
    }

    @MainActor
    func testQuickFilterAndAttributes() throws {
        try write("Bericht.pdf", "x"); try write("bild.jpg", "x"); try write("notiz.txt", "x")
        chmod(dir.appendingPathComponent("notiz.txt").path, 0o640)
        let pane = Pane(index: 5, url: dir)
        pane.filter = "b"
        XCTAssertEqual(pane.items.filter { !$0.isParent }.map(\.name), ["bild.jpg", "Bericht.pdf"].sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        XCTAssertEqual(pane.current?.isParent, false)          // Cursor auf dem ersten Treffer
        pane.filter = "*.txt"
        XCTAssertEqual(pane.items.filter { !$0.isParent }.map(\.name), ["notiz.txt"])
        XCTAssertEqual(pane.current?.permissions, "-rw-r-----")
        pane.filter = nil
        XCTAssertEqual(pane.items.filter { !$0.isParent }.count, 3)
        XCTAssertNotNil(pane.items.first { $0.name == "bild.jpg" }?.created)
        for k in ["tabs5", "tab5", "pane5"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    @MainActor
    func testUndo() throws {
        let app = AppModel()
        // Papierkorb
        let a = try write("a.txt", "A")
        var res: NSURL?
        try fm.trashItem(at: a, resultingItemURL: &res)
        app.record("Löschen", [.trashed(original: a, trash: res! as URL)])
        app.undo()
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "A")
        // Verschieben + Anlegen
        let b = dir.appendingPathComponent("b.txt")
        try fm.moveItem(at: a, to: b)
        let c = try write("c.txt", "C")
        app.record("Mix", [.moved(from: a, to: b), .created(c)])
        app.undo()
        XCTAssertTrue(fm.fileExists(atPath: a.path))
        XCTAssertFalse(fm.fileExists(atPath: b.path))
        XCTAssertFalse(fm.fileExists(atPath: c.path))            // liegt im Papierkorb
        // Mehrfach-Umbenennen mit Tausch
        let x = try write("x", "X"), y = try write("y", "Y")
        let plan = [RenameEntry(url: x, newName: "y"), RenameEntry(url: y, newName: "x")]
        try MultiRename.apply(plan)
        app.record("Tausch", [.renamed([RenameEntry(url: y, newName: "x"), RenameEntry(url: x, newName: "y")])])
        app.undo()
        XCTAssertEqual(try String(contentsOf: x, encoding: .utf8), "X")
        XCTAssertNil(app.undoTitle)
    }

    func testChecksum() throws {
        let u = try write("h.txt", "hallo")
        XCTAssertEqual(try Checksum.compute(u, .md5), "598d4c200461b81522a3328565c25f7c")
        XCTAssertEqual(try Checksum.compute(u, .sha256), "d3751d33f9cd5049c4af2b462735457e4d3baf130bcbb87f389e349fbaeb20b9")
    }

    func testGitStatus() throws {
        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
        }
        try XCTSkipUnless(Git.available)
        try git("init", "-q", "-b", "haupt")
        try write("fest.txt", "1"); try write("sub/inner.txt", "1")
        try git("add", "."); try git("commit", "-q", "-m", "x")
        try write("fest.txt", "2"); try write("neu/a.txt", "n"); try write("sub/inner.txt", "2"); try write("sub/plus.txt", "+")
        let r = try XCTUnwrap(Git.info(for: dir, items: [("fest.txt", false), ("neu", true), ("sub", true)]))
        XCTAssertEqual(r.info.branch, "haupt")
        XCTAssertEqual(r.states["fest.txt"], .modified)
        XCTAssertEqual(r.states["neu"], .untracked)
        XCTAssertEqual(r.states["sub"], .modified)
        let inner = try XCTUnwrap(Git.info(for: dir.appendingPathComponent("sub"), items: [("inner.txt", false), ("plus.txt", false)]))
        XCTAssertEqual(inner.states["inner.txt"], .modified)
        XCTAssertEqual(inner.states["plus.txt"], .untracked)
        XCTAssertNil(Git.info(for: fm.temporaryDirectory, items: []))
    }

    func testGitDiff() throws {
        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", dir.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
        }
        try XCTSkipUnless(Git.available)
        try git("init", "-q", "-b", "haupt")
        // Repo ohne Commit: Datei im Index gilt als komplett neu
        let f = try write("sub/Grüße.txt", "eins\nzwei\ndrei\n")
        try git("add", ".")
        let first = try XCTUnwrap(Git.diff(for: f))
        XCTAssertEqual(first.added, 3); XCTAssertEqual(first.removed, 0)
        try git("commit", "-q", "-m", "x")
        XCTAssertTrue(try XCTUnwrap(Git.diff(for: f)).isEmpty)
        // Index und Arbeitskopie zusammen gegenüber HEAD
        try write("sub/Grüße.txt", "eins\nZWEI\ndrei\nvier\n")
        try git("add", ".")
        try write("sub/Grüße.txt", "eins\nZWEI\ndrei\nvier\nfünf\n")
        let d = try XCTUnwrap(Git.diff(for: f))
        XCTAssertEqual(d.added, 3); XCTAssertEqual(d.removed, 1)
        XCTAssertEqual(d.lines.first?.kind, .hunk)
        let del = try XCTUnwrap(d.lines.first { $0.kind == .del })
        XCTAssertEqual(del.text, "zwei"); XCTAssertEqual(del.old, 2); XCTAssertNil(del.new)
        let last = try XCTUnwrap(d.lines.last { $0.kind == .add })
        XCTAssertEqual(last.text, "fünf"); XCTAssertEqual(last.new, 5)
    }

    func testDiffParser() {
        let text = """
        diff --git a/x b/x
        index 1..2 100644
        --- a/x
        +++ b/x
        @@ -10,2 +10,2 @@ func a()
         gleich
        -alt
        +neu
        \\ No newline at end of file
        """
        let d = Git.parseDiff(text, maxLines: 3)
        XCTAssertEqual(d.lines.map(\.kind), [.hunk, .context, .del])
        XCTAssertTrue(d.truncated)
        XCTAssertEqual(d.lines[1].old, 10); XCTAssertEqual(d.lines[1].new, 10)
        XCTAssertEqual(d.lines[2].old, 11)
        XCTAssertEqual(d.added, 1); XCTAssertEqual(d.removed, 1)
        XCTAssertTrue(Git.parseDiff("Binary files a/x and b/x differ\n").binary)
    }

    func testSFTPListParsing() {
        let out = """
        sftp> ls -lan
        drwxr-xr-x    ? 501      0             288 Dec  9 23:06 .
        -rw-r--r--    ? 501      0               6 Dec  9 22:39 a b ä.txt
        lrwxr-xr-x    ? 501      0               3 Jan  2  2024 link
        drwx------    ? 501      20             64 Mar 15 08:01 Ordner
        """
        let e = SFTPConnection.parse(out)
        XCTAssertEqual(e.map(\.name), ["a b ä.txt", "link", "Ordner"])
        XCTAssertEqual(e[0].size, 6)
        XCTAssertEqual(e[0].mode, 0o644)
        XCTAssertTrue(e[1].isLink)
        XCTAssertEqual(Calendar.current.component(.year, from: e[1].modified!), 2024)
        XCTAssertTrue(e[2].isDir)
        XCTAssertEqual(e[2].mode, 0o700)
    }

    /// Echter Durchlauf gegen einen lokalen Test-sshd (MC_SSHD_DIR mit userkey; Port 22222)
    func testSFTPRoundTrip() async throws {
        guard let sshd = ProcessInfo.processInfo.environment["MC_SSHD_DIR"] else { throw XCTSkip("kein Test-sshd") }
        let host = RemoteHost(destination: "127.0.0.1", port: 22222, identity: sshd + "/userkey",
                              options: "-o UserKnownHostsFile=\(sshd)/known_hosts -o StrictHostKeyChecking=accept-new")
        let c = try await SFTPConnection.connect(host)
        defer { c.disconnect() }
        XCTAssertEqual(c.home, NSHomeDirectory())
        let remoteDir = dir.appendingPathComponent("server").path
        try fm.createDirectory(atPath: remoteDir, withIntermediateDirectories: true)
        let local = try write("lokal/Grüße mit Leerzeichen.txt", "hallo")
        try write("lokal/tief/x.txt", "x")
        // Hochladen (Datei und Ordner), Liste, Umbenennen
        try c.upload(local, to: remoteDir + "/Grüße mit Leerzeichen.txt")
        try c.upload(dir.appendingPathComponent("lokal/tief"), to: remoteDir + "/tief")
        try c.mkdir(remoteDir + "/Neu Ä")
        XCTAssertEqual(Set(try c.list(remoteDir).map(\.name)), ["Grüße mit Leerzeichen.txt", "tief", "Neu Ä"])
        try c.rename(remoteDir + "/Grüße mit Leerzeichen.txt", remoteDir + "/stern*name.txt")
        XCTAssertTrue(fm.fileExists(atPath: remoteDir + "/stern*name.txt"))
        // Herunterladen
        let back = dir.appendingPathComponent("zurück")
        try c.download(remoteDir + "/tief", to: back)
        XCTAssertEqual(try String(contentsOf: back.appendingPathComponent("x.txt"), encoding: .utf8), "x")
        let one = try c.downloadToTemp(remoteDir + "/stern*name.txt")
        XCTAssertEqual(try String(contentsOf: one, encoding: .utf8), "hallo")
        // Sonderzeichen im Namen: Platzhalter, Backslash, Anführungszeichen
        try write("lokal/q?.txt", "q"); try write("lokal/qa.txt", "a")
        try c.upload(dir.appendingPathComponent("lokal/q?.txt"), to: remoteDir + "/q?.txt")
        try c.upload(dir.appendingPathComponent("lokal/qa.txt"), to: remoteDir + "/qa.txt")
        try c.rename(remoteDir + "/qa.txt", remoteDir + "/b\\s \"x\"")
        try c.remove(remoteDir + "/q?.txt", isDir: false)          // darf nicht auch qa.txt treffen
        XCTAssertTrue(fm.fileExists(atPath: remoteDir + "/b\\s \"x\""))
        try c.remove(remoteDir + "/b\\s \"x\"", isDir: false)
        // Rekursiv löschen
        try c.remove(remoteDir + "/tief", isDir: true)
        try c.remove(remoteDir + "/stern*name.txt", isDir: false)
        XCTAssertEqual(try c.list(remoteDir).map(\.name), ["Neu Ä"])
        XCTAssertTrue(c.exec("pwd", in: remoteDir).contains("server"))
        // Fehler kommen als lesbare Meldung
        XCTAssertThrowsError(try c.list(remoteDir + "/gibtsnicht"))
    }
}

final class MarkdownTests: XCTestCase {
    func testHighlight() throws {
        // highlight.js liegt als Ressource bei – auch im Testlauf auffindbar
        XCTAssertTrue(Highlight.available)
        XCTAssertTrue(Highlight.script.contains("registerLanguage(\"dockerfile\""))
        XCTAssertTrue(Highlight.css.contains("prefers-color-scheme: dark"))
        let u = { (p: String) in URL(fileURLWithPath: "/tmp/\(p)") }
        XCTAssertEqual(Highlight.language(for: u("a.swift")), "swift")
        XCTAssertEqual(Highlight.language(for: u("App.TSX")), "typescript")
        XCTAssertEqual(Highlight.language(for: u("Makefile")), "makefile")
        XCTAssertEqual(Highlight.language(for: u("CMakeLists.txt")), "cmake")
        XCTAssertEqual(Highlight.language(for: u(".zshrc")), "bash")
        XCTAssertEqual(Highlight.language(for: u("Package.resolved")), "json")
        XCTAssertNil(Highlight.language(for: u("notizen.txt")))
        XCTAssertNil(Highlight.language(for: u("bild.png")))
        // Seite: Quelltext maskiert, Skripte nur mit Nonce, kein Netz
        let page = Highlight.page(code: "let a = \"<b>\" </script>", language: "swift", fontSize: 12)
        XCTAssertTrue(page.contains("&lt;/script&gt;"))
        XCTAssertFalse(page.contains("let a = \"<b>"))
        XCTAssertTrue(page.contains("default-src 'none'"))
        // Binärdateien und zu große Dateien zeigt weiter Quick Look
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zb-hl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bin = dir.appendingPathComponent("x.c"); try Data([0x41, 0, 0x42]).write(to: bin)
        XCTAssertNil(Highlight.text(of: bin))
        let src = dir.appendingPathComponent("y.c"); try "int main() {}".write(to: src, atomically: true, encoding: .utf8)
        XCTAssertEqual(Highlight.text(of: src), "int main() {}")
        // Markdown-Codeblöcke tragen die Sprache für highlight.js
        let h = Markdown.html("```Swift\nlet x = 1\n```\n", baseURL: nil)
        XCTAssertTrue(h.contains("<code class=\"language-swift\">"), h)
    }

    func testMarkdownToHTML() {
        let md = """
        # Titel

        Absatz mit **fett**, *kursiv*, `code` und [Link](https://example.com) <script>x</script>.

        - eins
        - zwei

        | Taste | Aktion |
        |---|:---:|
        | F5 | Kopieren |

        ```swift
        let a = 1 < 2
        ```

        > Zitat
        """
        let h = Markdown.html(md, baseURL: nil)
        XCTAssertTrue(h.contains("<h1>Titel</h1>"))
        XCTAssertTrue(h.contains("<strong>fett</strong>"))
        XCTAssertTrue(h.contains("<em>kursiv</em>"))
        XCTAssertTrue(h.contains("<code>code</code>"))
        XCTAssertTrue(h.contains("<a href=\"https://example.com\">Link</a>"))
        XCTAssertFalse(h.contains("<script>"))                       // rohes HTML wird nie übernommen
        XCTAssertTrue(h.contains("<ul>") && h.contains("<li>"))
        XCTAssertTrue(h.contains("<th>Taste</th>"))
        XCTAssertTrue(h.contains("<td style=\"text-align:center\">Kopieren</td>"))
        XCTAssertTrue(h.contains("let a = 1 &lt; 2"))
        XCTAssertTrue(h.contains("<blockquote>"))
    }
}

final class FolderPreviewTests: XCTestCase {
    func testScan() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("zb-scan-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        func write(_ p: String, _ bytes: Int) throws {
            let u = dir.appendingPathComponent(p)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 65, count: bytes).write(to: u)
        }
        // Platzangaben zählen den belegten Platz (APFS rundet auf Blöcke)
        func alloc(_ ps: String...) -> Int64 {
            ps.reduce(0) { $0 + Int64((try? dir.appendingPathComponent($1)
                .resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) }
        }
        try write("README.md", 10); try write("gross.mov", 5000); try write("a.png", 100); try write("b.png", 100)
        try write("sub/tief/c.png", 300); try write("sub/x.txt", 20); try write(".versteckt", 1)
        let s = FolderScanner.scan(dir, budget: nil)
        XCTAssertTrue(s.complete)
        XCTAssertEqual(s.directFiles, 5)          // inkl. .versteckt
        XCTAssertEqual(s.directDirs, 1)
        XCTAssertEqual(s.files, 7)
        XCTAssertEqual(s.dirs, 2)
        XCTAssertEqual(s.hidden, 1)
        XCTAssertEqual(s.size, 5531)
        XCTAssertEqual(s.allocated, alloc("README.md", "gross.mov", "a.png", "b.png", "sub/tief/c.png", "sub/x.txt", ".versteckt"))
        XCTAssertEqual(s.largest.first?.url.lastPathComponent, "gross.mov")
        XCTAssertEqual(s.byExtension["png"], alloc("a.png", "b.png", "sub/tief/c.png"))
        XCTAssertEqual(s.hiddenSize, alloc(".versteckt"))
        XCTAssertEqual(s.unallocated, 0)
        XCTAssertNotEqual(s.newest?.url.lastPathComponent, ".versteckt")
        XCTAssertEqual(s.readme?.lastPathComponent, "README.md")
        XCTAssertEqual(s.images.map(\.lastPathComponent), ["a.png", "b.png"])   // nur oberste Ebene
        XCTAssertEqual(s.entries.first?.url.lastPathComponent, "sub")           // Ordner zuerst, ohne Versteckte
        XCTAssertFalse(s.entries.contains { $0.url.lastPathComponent.hasPrefix(".") })
        // Pakete zählen als Einheit: größte „Datei“ ist das ganze Paket
        try write("Tool.app/Contents/MacOS/tool", 4000); try write("Tool.app/Contents/Resources/big.dat", 3000)
        let p = FolderScanner.scan(dir, budget: nil)
        XCTAssertEqual(p.largest.first?.url.lastPathComponent, "Tool.app")
        let app = alloc("Tool.app/Contents/MacOS/tool", "Tool.app/Contents/Resources/big.dat")
        XCTAssertEqual(p.largest.first?.size, app)
        XCTAssertEqual(p.byExtension["app"], app)
        // Sparse-Datei (wie Docker.raw): logisch 2 GB, belegt fast nichts – zählt nicht als Platz
        let raw = dir.appendingPathComponent("vm/Docker.raw")
        try fm.createDirectory(at: raw.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: raw.path, contents: nil)
        let h = try FileHandle(forWritingTo: raw)
        try h.truncate(atOffset: 2_000_000_000); try h.close()
        let sp = FolderScanner.scan(dir, budget: nil)
        XCTAssertEqual(sp.size - p.size, 2_000_000_000)
        XCTAssertLessThan(sp.allocated - p.allocated, 1_000_000)
        XCTAssertGreaterThan(sp.unallocated, 1_990_000_000)
        XCTAssertEqual(sp.sparsest?.url.lastPathComponent, "Docker.raw")
        XCTAssertNotEqual(sp.largest.first?.url.lastPathComponent, "Docker.raw")
        try fm.removeItem(at: raw.deletingLastPathComponent())
        XCTAssertFalse(p.largest.contains { $0.url.lastPathComponent == "big.dat" })
        // Zeitlimit: bricht ab und meldet es
        for i in 0..<3000 { try write("viel/\(i).txt", 1) }
        let partial = FolderScanner.scan(dir, budget: 0)
        XCTAssertTrue(partial.stopped)
        XCTAssertFalse(partial.complete)
    }

    func testAppInfo() throws {
        let a = try XCTUnwrap(AppInfo.load(URL(fileURLWithPath: "/System/Applications/Calculator.app")))
        XCTAssertEqual(a.bundleID, "com.apple.calculator")
        XCTAssertEqual(a.signature, "gültig")
        XCTAssertFalse(a.architectures.isEmpty)
        XCTAssertNotNil(a.version)
    }

    func testGitLog() throws {
        try XCTSkipUnless(Git.available)
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let commits = Git.log(for: repo, limit: 3)
        XCTAssertEqual(commits.count, 3)
        XCTAssertFalse(commits[0].subject.isEmpty)
    }
}
