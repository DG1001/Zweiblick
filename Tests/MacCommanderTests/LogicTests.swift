import XCTest
@testable import MacCommander

final class LogicTests: XCTestCase {
    var dir: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.appendingPathComponent("mc-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? fm.removeItem(at: dir) }

    @discardableResult
    func write(_ path: String, _ s: String, date: Date? = nil) throws -> URL {
        let u = dir.appendingPathComponent(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: u, atomically: true, encoding: .utf8)
        if let date { try fm.setAttributes([.modificationDate: date], ofItemAtPath: u.path) }
        return u
    }
    func read(_ path: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(path), encoding: .utf8) }

    func testSearch() throws {
        try write("a.txt", "Hallo Welt"); try write("sub/Übersicht.md", "nichts"); try write(".geheim.txt", "Hallo")
        func find(_ q: SearchQuery) -> [String] {
            var r: [String] = []; Search.run(q) { r.append($0.lastPathComponent.precomposedStringWithCanonicalMapping) }
            return r.sorted()
        }
        var paths: [String] = []
        Search.run(SearchQuery(root: dir, pattern: "über", text: "nichts")) { paths.append($0.path.precomposedStringWithCanonicalMapping) }
        XCTAssertEqual(paths, [dir.path + "/sub/Übersicht.md"])
        XCTAssertEqual(find(SearchQuery(root: dir, pattern: "*.txt")), ["a.txt"])
        XCTAssertEqual(find(SearchQuery(root: dir, pattern: "über")), ["Übersicht.md"])
        XCTAssertEqual(find(SearchQuery(root: dir, text: "hallo")), ["a.txt"])
        XCTAssertEqual(find(SearchQuery(root: dir, pattern: "*.md", recursive: false)), [])
    }

    func testRenameMasks() {
        var r = RenameRules(); r.nameMask = "Foto_[C]"; r.digits = 3; r.start = 5
        XCTAssertEqual(MultiRename.newName("IMG.JPG", isDir: false, index: 1, rules: r), "Foto_006.JPG")
        r = RenameRules(); r.search = "a"; r.replace = "o"; r.letterCase = .upper
        XCTAssertEqual(MultiRename.newName("anna", isDir: false, index: 0, rules: r), "ONNO")
        XCTAssertEqual(MultiRename.newName("x[E].txt", isDir: false, index: 0, rules: RenameRules()), "x[E].txt")
    }

    func testRenameSwapAndConflicts() throws {
        let a = try write("a", "A"), b = try write("b", "B")
        try MultiRename.apply([RenameEntry(url: a, newName: "b"), RenameEntry(url: b, newName: "a")])
        XCTAssertEqual(try read("a"), "B"); XCTAssertEqual(try read("b"), "A")
        var r = RenameRules(); r.nameMask = "gleich"
        XCTAssertTrue(MultiRename.plan([a, b], rules: r).allSatisfy { $0.problem != nil })
        r.nameMask = "b"
        XCTAssertEqual(MultiRename.plan([a], rules: r)[0].problem, "existiert bereits")
    }

    func testRenameRollback() throws {
        let a = try write("a", "A"), b = try write("b", "B")
        try write("besetzt", "X")
        XCTAssertThrowsError(try MultiRename.apply([RenameEntry(url: a, newName: "neu"), RenameEntry(url: b, newName: "besetzt")]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), ["a", "b", "besetzt"])
    }

    func testCompare() throws {
        let t = Date(timeIntervalSince1970: 1_000_000)
        try write("l/gleich", "1", date: t); try write("r/gleich", "1", date: t)
        try write("l/neu", "22", date: t.addingTimeInterval(100)); try write("r/neu", "2", date: t)
        try write("l/inhalt", "ab", date: t); try write("r/inhalt", "cd", date: t)
        try write("l/nurL", "x"); try write("r/sub/nurR", "x")
        try write("l/sub/s", "1", date: t); try write("r/sub/s", "1", date: t)
        let l = dir.appendingPathComponent("l"), r = dir.appendingPathComponent("r")
        let d = try Compare.run(l, r, recursive: true, byContent: false, includeHidden: false)
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: d.map { ($0.path, $0.kind) }),
                       ["neu": .newerLeft, "nurL": .onlyLeft, "sub/nurR": .onlyRight])
        let c = try Compare.run(l, r, recursive: false, byContent: true, includeHidden: false)
        XCTAssertTrue(c.contains(DirDiff(path: "inhalt", kind: .different, isDir: false)))
        XCTAssertEqual(Compare.marks(d, left: true), ["neu", "nurL"])
        XCTAssertEqual(Compare.marks(d, left: false), [])
    }

    @MainActor
    func testArchive() async throws {
        try write("inhalt/Ordner/Grüße.txt", "hi")
        for (name, args) in [("t.zip", ["-a", "-cf"]), ("t.tar.gz", ["-czf"])] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            p.arguments = args + [dir.appendingPathComponent(name).path, "-C", dir.appendingPathComponent("inhalt").path, "Ordner"]
            p.environment = ["LC_ALL": "en_US.UTF-8"]
            try p.run(); p.waitUntilExit()
            let archive = dir.appendingPathComponent(name)
            let root = try await ArchiveStore.shared.open(archive)
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Ordner/Grüße.txt"), encoding: .utf8), "hi")
            XCTAssertEqual(ArchiveStore.shared.displayPath(root.appendingPathComponent("Ordner")), archive.path + "/Ordner")
            XCTAssertEqual(ArchiveStore.shared.realFolder(root.appendingPathComponent("Ordner")), archive.deletingLastPathComponent())
        }
        let broken = try write("kaputt.zip", "kein zip")
        do { _ = try await ArchiveStore.shared.open(broken); XCTFail("Fehler erwartet") } catch {}
        ArchiveStore.shared.cleanup()
    }

    @MainActor
    func testTabsAndSymlinkedFolder() throws {
        try write("sub/c.txt", "x")
        try fm.createSymbolicLink(at: dir.appendingPathComponent("link"), withDestinationURL: dir.appendingPathComponent("sub"))
        let pane = Pane(index: 9, url: dir)
        pane.newTab()
        pane.navigate(to: dir.appendingPathComponent("link"))
        XCTAssertNil(pane.error)
        XCTAssertEqual(pane.items.map(\.name), ["..", "c.txt"])
        pane.selectTab(0)
        XCTAssertEqual(pane.url.path, dir.path)
        pane.selectTab(1)
        XCTAssertEqual(pane.url.lastPathComponent, "link")
        pane.closeTab(1)
        XCTAssertEqual(pane.tabs.count, 1)
        XCTAssertEqual(pane.url.path, dir.path)
        for k in ["tabs9", "tab9", "pane9"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    @MainActor
    func testHistoryAndMarking() throws {
        try write("a/x.jpg", ""); try write("a/y.png", ""); try write("a/z.txt", ""); try write("b/q", "")
        let pane = Pane(index: 8, url: dir)
        pane.navigate(to: dir.appendingPathComponent("a"))
        pane.navigate(to: dir.appendingPathComponent("b"))
        pane.goBack()
        XCTAssertEqual(pane.url.lastPathComponent, "a")
        pane.goBack()
        XCTAssertEqual(pane.url.standardizedFileURL.path, dir.standardizedFileURL.path)
        XCTAssertEqual(pane.current?.name, "a")            // zurück wählt den Ordner, aus dem man kam
        pane.goForward(); pane.goForward()
        XCTAssertEqual(pane.url.lastPathComponent, "b")
        XCTAssertTrue(pane.forward.isEmpty)

        pane.navigate(to: dir.appendingPathComponent("a"))
        pane.selectPattern("*.jpg;*.png", select: true)
        XCTAssertEqual(Set(pane.marked.map(\.lastPathComponent)), ["x.jpg", "y.png"])
        pane.invertMarks()
        XCTAssertEqual(Set(pane.marked.map(\.lastPathComponent)), ["z.txt"])
        pane.marked = []
        pane.cursor = 1
        pane.markRange(to: 3)
        XCTAssertEqual(pane.marked.count, 3)
        XCTAssertEqual(pane.crumbs.last?.title, "a")
        XCTAssertEqual(pane.crumbs.first?.url.path, "/")
        for k in ["tabs8", "tab8", "pane8"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    @MainActor
    func testWatcherReloads() async throws {
        let pane = Pane(index: 7, url: dir)
        try write("neu.txt", "x")
        for _ in 0..<40 where !pane.items.contains(where: { $0.name == "neu.txt" }) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(pane.items.contains { $0.name == "neu.txt" })
        for k in ["tabs7", "tab7", "pane7"] { UserDefaults.standard.removeObject(forKey: k) }
    }

    @MainActor
    func testZipRoundTrip() async throws {
        try write("src/-strich.txt", "a"); try write("src/Ordner/Grüße.txt", "b")
        let zip = dir.appendingPathComponent("out.zip")
        XCTAssertNil(AppModel.zip(["-strich.txt", "Ordner"], in: dir.appendingPathComponent("src"), to: zip))
        let root = try await ArchiveStore.shared.open(zip)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("-strich.txt"), encoding: .utf8), "a")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Ordner/Grüße.txt"), encoding: .utf8), "b")
        XCTAssertEqual(Pane(index: 6, url: root).crumbs.last?.title, "out.zip")
        XCTAssertNotNil(AppModel.zip(["fehlt"], in: dir, to: dir.appendingPathComponent("x.zip")))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("x.zip").path))
        ArchiveStore.shared.cleanup()
        for k in ["tabs6", "tab6", "pane6"] { UserDefaults.standard.removeObject(forKey: k) }
    }
}
