import SwiftUI
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers
import Security

// MARK: - Auszählen

struct SizedFile: Sendable, Identifiable {
    let url: URL
    let size: Int64
    var id: URL { url }
}

struct DatedFile: Sendable {
    let url: URL
    let date: Date
}

struct FolderEntry: Sendable, Identifiable {
    let url: URL
    let isDir: Bool
    var id: URL { url }
}

/// Kennzahlen eines Ordners (rekursiv)
struct FolderStats: Sendable {
    var directFiles = 0
    var directDirs = 0
    var files = 0
    var dirs = 0
    var hidden = 0
    var size: Int64 = 0          // Summe der Dateigrößen (logisch)
    var allocated: Int64 = 0     // tatsächlich belegter Platz – Hauptwert, wie Finder und du
    var unallocated: Int64 = 0   // logisch größer als belegt: Sparse-Dateien (Docker.raw, VM-Images), iCloud-Platzhalter
    var sparsest: SizedFile?     // Datei mit dem größten nicht belegten Anteil
    var newest: DatedFile?
    var byExtension: [String: Int64] = [:]   // nur sichtbare Dateien, belegter Platz
    var hiddenSize: Int64 = 0                  // Dateien in versteckten Pfaden (.git, .cache …)
    var largest: [SizedFile] = []
    var entries: [FolderEntry] = []      // Inhalt der obersten Ebene (sortiert, gekürzt)
    var images: [URL] = []               // Bilder der obersten Ebene (für das Raster)
    var readme: URL?
    var complete = false
    var stopped = false                  // Zeitlimit erreicht

    static let maxEntries = 60
    static let maxImages = 30
}

enum FolderScanner {
    static let readmeNames = ["readme.md", "readme.markdown", "readme.txt", "readme"]

    /// Zählt `dir` aus. `budget` begrenzt die Zeit (nil = bis zum Ende); `progress` meldet Zwischenstände.
    static func scan(_ dir: URL, budget: TimeInterval?, progress: (FolderStats) -> Void = { _ in }) -> FolderStats {
        var s = FolderStats()
        let fm = FileManager.default
        let start = Date()
        var lastReport = start

        // Oberste Ebene: direkte Anzahl, Inhaltsliste, Bilder, README
        let top = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                               options: [])) ?? []
        var entries: [FolderEntry] = []
        for u in top {
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isDir = (v?.isDirectory ?? false) && !(v?.isPackage ?? false)
            let name = u.lastPathComponent
            if isDir { s.directDirs += 1 } else { s.directFiles += 1 }
            if !name.hasPrefix(".") { entries.append(FolderEntry(url: u, isDir: isDir)) }
            if !isDir, s.readme == nil, readmeNames.contains(name.lowercased()) { s.readme = u }
            if !isDir, !name.hasPrefix("."), isImage(u) { s.images.append(u) }
        }
        entries.sort { a, b in a.isDir != b.isDir ? a.isDir : a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending }
        s.entries = Array(entries.prefix(FolderStats.maxEntries))
        s.images.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        s.images = Array(s.images.prefix(FolderStats.maxImages))
        progress(s)

        // Rekursiv: Größe, Typen, größte und neueste Datei.
        // Pakete (Apps, Bibliotheken …) zählen dabei als eine Einheit – „Visual Studio Code.app 650 MB“
        // ist nützlicher als eine Datei tief in ihrem Inneren.
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey,
                                      .totalFileAllocatedSizeKey, .contentModificationDateKey, .isHiddenKey]
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: keys, options: [],
                                    errorHandler: { _, _ in true }) else { s.complete = true; return s }
        var n = 0
        let base = dir.standardizedFileURL.path
        var pkg: (prefix: String, url: URL, size: Int64, date: Date?)?

        func consider(_ url: URL, size: Int64, date: Date?) {
            if size > (s.largest.count < 5 ? -1 : s.largest[s.largest.count - 1].size) {
                s.largest.append(SizedFile(url: url, size: size))
                s.largest.sort { $0.size > $1.size }
                if s.largest.count > 5 { s.largest.removeLast() }
            }
            if let date, date > (s.newest?.date ?? .distantPast) { s.newest = DatedFile(url: url, date: date) }
        }
        func flushPackage() {
            if let p = pkg { consider(p.url, size: p.size, date: p.date) }
            pkg = nil
        }

        while let u = e.nextObject() as? URL {
            n += 1
            if n % 256 == 0 {
                if Task.isCancelled { return s }
                let now = Date()
                if let budget, now.timeIntervalSince(start) > budget { flushPackage(); s.stopped = true; return s }
                if now.timeIntervalSince(lastReport) > 0.25 { lastReport = now; progress(s) }
            }
            let path = u.standardizedFileURL.path
            if let p = pkg, !path.hasPrefix(p.prefix) { flushPackage() }
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { continue }
            let isHidden = (v.isHidden ?? false) || u.lastPathComponent.hasPrefix(".")
            if isHidden { s.hidden += 1 }
            // Liegt der Eintrag irgendwo in einem versteckten Pfad (z. B. .git/objects)?
            let inHidden = isHidden || path.dropFirst(base.count).contains("/.")
            if v.isDirectory == true && v.isSymbolicLink != true {
                s.dirs += 1
                if pkg == nil, v.isPackage == true, !inHidden {
                    pkg = (path + "/", u, 0, v.contentModificationDate)
                }
                continue
            }
            s.files += 1
            // Platzangaben rechnen mit dem belegten Platz: eine Sparse-Datei wie Docker.raw ist logisch
            // fast 1 TB groß, belegt aber nur, was wirklich beschrieben wurde
            let logical = Int64(v.fileSize ?? 0)
            let size = Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
            s.size += logical
            s.allocated += size
            if logical > size {
                s.unallocated += logical - size
                if logical - size > (s.sparsest?.size ?? 0) { s.sparsest = SizedFile(url: u, size: logical - size) }
            }
            if inHidden { s.hiddenSize += size; continue }
            if pkg != nil {
                pkg!.size += size
                if let d = v.contentModificationDate, d > (pkg!.date ?? .distantPast) { pkg!.date = d }
                let ext = pkg!.url.pathExtension.lowercased()
                s.byExtension[ext.isEmpty ? "" : ext, default: 0] += size
                continue
            }
            let ext = u.pathExtension.lowercased()
            s.byExtension[ext.isEmpty ? "" : ext, default: 0] += size
            consider(u, size: size, date: v.contentModificationDate)
        }
        flushPackage()
        s.complete = true
        return s
    }

    static func isImage(_ u: URL) -> Bool {
        guard let t = UTType(filenameExtension: u.pathExtension) else { return false }
        return t.conforms(to: .image)
    }
}

// MARK: - Git-Verlauf & App-Infos

struct GitCommit: Sendable, Identifiable {
    let hash: String
    let subject: String
    let author: String
    let date: Date
    var id: String { hash }
}

extension Git {
    /// Letzte Commits, die diesen Ordner betreffen
    static func log(for dir: URL, limit: Int = 8) -> [GitCommit] {
        guard available else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "log", "-n", String(limit), "--format=%h%x1f%s%x1f%an%x1f%at", "--", "."]
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4, let t = TimeInterval(f[3]) else { return nil }
            return GitCommit(hash: f[0], subject: f[1], author: f[2], date: Date(timeIntervalSince1970: t))
        }
    }
}

struct AppInfo: Sendable {
    var name: String
    var version: String?
    var build: String?
    var bundleID: String?
    var minimumOS: String?
    var copyright: String?
    var architectures: [String] = []
    var signer: String?
    var teamID: String?
    var signature: String = "nicht geprüft"

    static func load(_ url: URL) -> AppInfo? {
        guard let b = Bundle(url: url), let info = b.infoDictionary else { return nil }
        var a = AppInfo(name: (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String ?? url.deletingPathExtension().lastPathComponent)
        a.version = info["CFBundleShortVersionString"] as? String
        a.build = info["CFBundleVersion"] as? String
        a.bundleID = info["CFBundleIdentifier"] as? String
        a.minimumOS = info["LSMinimumSystemVersion"] as? String
        a.copyright = info["NSHumanReadableCopyright"] as? String
        a.architectures = (b.executableArchitectures ?? []).compactMap {
            switch $0.intValue {
            case NSBundleExecutableArchitectureARM64: "Apple Silicon"
            case NSBundleExecutableArchitectureX86_64: "Intel"
            default: nil
            }
        }
        // Signatur: wer hat signiert, ist sie gültig?
        var code: SecStaticCode?
        if SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code {
            var dict: CFDictionary?
            if SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &dict) == errSecSuccess,
               let d = dict as? [String: Any] {
                a.teamID = d[kSecCodeInfoTeamIdentifier as String] as? String
                if let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate], let first = certs.first {
                    a.signer = SecCertificateCopySubjectSummary(first) as String?
                }
                let flags = (d[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
                if flags & 0x0002 != 0 { a.signer = "ad hoc (ohne Zertifikat)" }   // kSecCodeSignatureAdhoc
                if d[kSecCodeInfoIdentifier as String] == nil { a.signature = "nicht signiert" }
            }
            if a.signature != "nicht signiert" {
                a.signature = SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess ? "gültig" : "ungültig oder verändert"
            }
        }
        return a
    }
}

// MARK: - Modell

@MainActor
final class FolderPreviewModel: ObservableObject {
    @Published private(set) var stats = FolderStats()
    @Published private(set) var running = false
    @Published private(set) var commits: [GitCommit] = []
    @Published private(set) var app: AppInfo?
    @Published private(set) var git: GitInfo?
    private var task: Task<Void, Never>?
    private var url: URL?

    /// Fertige Ergebnisse der letzten Ordner (Cursor zurück = sofort da)
    private static var cache: [URL: (stats: FolderStats, at: Date)] = [:]

    func load(_ url: URL, isPackage: Bool, inGit: Bool, budget: TimeInterval? = 2.5, onComplete: @escaping (FolderStats) -> Void) {
        task?.cancel()
        self.url = url
        commits = []
        app = nil
        git = nil
        if let c = Self.cache[url], Date().timeIntervalSince(c.at) < 120 {
            stats = c.stats; running = false
        } else {
            stats = FolderStats(); running = true
        }
        task = Task {
            if inGit {
                commits = await Task.detached { Git.log(for: url) }.value
                git = await Task.detached { Git.info(for: url, items: [])?.info }.value
            }
            if isPackage { app = await Task.detached { AppInfo.load(url) }.value }
            guard running else { return }
            // Zwischenstände über einen Stream, damit die Anzeige mitläuft
            let (stream, cont) = AsyncStream.makeStream(of: FolderStats.self, bufferingPolicy: .bufferingNewest(1))
            let worker = Task.detached {
                let s = FolderScanner.scan(url, budget: budget) { cont.yield($0) }
                cont.yield(s)
                cont.finish()
            }
            await withTaskCancellationHandler {
                for await s in stream { stats = s }
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, self.url == url else { return }
            running = false
            if stats.complete {
                Self.cache[url] = (stats, Date())
                if Self.cache.count > 40, let oldest = Self.cache.min(by: { $0.value.at < $1.value.at })?.key {
                    Self.cache.removeValue(forKey: oldest)
                }
                onComplete(stats)
            }
        }
    }

    func cancel() { task?.cancel() }
}

// MARK: - Ansicht

struct FolderPreview: View {
    @EnvironmentObject var appModel: AppModel
    @ObservedObject var pane: Pane
    let item: FileItem
    @StateObject private var model = FolderPreviewModel()
    @State private var section: Section?

    enum Section: String, CaseIterable, Identifiable {
        case app = "App", readme = "README", content = "Inhalt", images = "Bilder", git = "Git"
        var id: String { rawValue }
    }

    private var url: URL { item.url }

    private var sections: [Section] {
        var s: [Section] = []
        if item.isPackage, model.app != nil { s.append(.app) }
        if model.stats.readme != nil { s.append(.readme) }
        s.append(.content)
        if model.stats.images.count >= 3 { s.append(.images) }
        if !model.commits.isEmpty { s.append(.git) }
        return s
    }

    /// Ohne Auswahl: das Aussagekräftigste zuerst
    private var current: Section {
        if let section, sections.contains(section) { return section }
        if sections.contains(.app) { return .app }
        if sections.contains(.readme) { return .readme }
        let imgs = model.stats.images.count
        if imgs >= 3 && imgs * 2 >= model.stats.directFiles { return .images }
        return .content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary.padding(.horizontal, 12).padding(.vertical, 10)
            if sections.count > 1 {
                Picker("", selection: Binding(get: { current }, set: { section = $0 })) {
                    ForEach(sections) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
            Divider()
            detail
        }
        .task(id: url) { start(budget: 2.5) }
        .onDisappear { model.cancel() }
    }

    private func start(budget: TimeInterval?) {
        let inGit = Git.available && Git.root(for: url) != nil
        let key = url
        model.load(url, isPackage: item.isPackage, inGit: inGit, budget: budget) { s in
            // Ergebnis auch in die Größenspalte des Panels übernehmen
            if pane.items.contains(where: { $0.url == key }) { pane.dirSizes[key] = s.allocated }
        }
    }

    /// Im Panel zur Datei springen
    private func reveal(_ file: URL) {
        appModel.active = pane.index
        pane.navigate(to: file.deletingLastPathComponent(), select: file.lastPathComponent)
    }

    // MARK: Kennzahlen

    private var summary: some View {
        let s = model.stats
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
            GridRow {
                label("Inhalt")
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(count(s.directFiles, "Datei", "Dateien")), \(count(s.directDirs, "Ordner", "Ordner"))")
                    if s.files + s.dirs > s.directFiles + s.directDirs {
                        Text("insgesamt \(count(s.files, "Datei", "Dateien")) in \(count(s.dirs, "Ordner", "Ordnern"))\(s.complete ? "" : " …")")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            GridRow {
                label("Größe")
                HStack(spacing: 6) {
                    Text((s.complete ? "" : "mind. ") + Fmt.bytes(s.allocated))
                    if model.running { ProgressView().controlSize(.mini) }
                    if s.stopped && !model.running {
                        Text("Zählung angehalten").foregroundStyle(.orange)
                        Button("Weiterzählen") { start(budget: nil) }.buttonStyle(.link)
                    }
                }
            }
            if s.unallocated > 100_000_000, s.unallocated * 10 > s.allocated {
                GridRow {
                    label("")
                    Text(sparseNote(s)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("Sparse-Dateien (z. B. Festplatten-Images von Docker oder virtuellen Maschinen) und "
                              + "iCloud-Dateien, die nur in der Cloud liegen, sind logisch größer, als sie Platz belegen.")
                }
            }
            if let n = s.newest {
                GridRow {
                    label("Zuletzt")
                    Button { reveal(n.url) } label: {
                        HStack(spacing: 4) {
                            Text(relative(n.url)).lineLimit(1).truncationMode(.middle)
                            Text("· " + Self.relativeDate.localizedString(for: n.date, relativeTo: Date())).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain).help("Im Panel zeigen")
                }
            }
            if s.hidden > 0 {
                GridRow { label("Versteckt"); Text(count(s.hidden, "Eintrag", "Einträge")).foregroundStyle(.secondary) }
            }
        }
        .font(.system(size: 12))
    }

    /// „logisch 1,45 TB – 954 GB davon nicht belegt (größter Anteil: Docker.raw)“
    private func sparseNote(_ s: FolderStats) -> String {
        var t = "logisch \(Fmt.bytes(s.size)) – \(Fmt.bytes(s.unallocated)) davon nicht belegt"
        if let f = s.sparsest, f.size * 2 > s.unallocated { t += " (vor allem \(f.url.lastPathComponent))" }
        return t
    }

    private func label(_ t: String) -> some View {
        Text(t).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }

    private func count(_ n: Int, _ one: String, _ many: String) -> String {
        "\(n.formatted()) \(n == 1 ? one : many)"
    }

    private func relative(_ u: URL) -> String {
        let base = url.path
        return u.path.hasPrefix(base + "/") ? String(u.path.dropFirst(base.count + 1)) : u.lastPathComponent
    }

    static let relativeDate: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "de_DE"); f.unitsStyle = .full; return f
    }()

    // MARK: Bereiche

    @ViewBuilder private var detail: some View {
        switch current {
        case .readme:
            if let r = model.stats.readme {
                if Markdown.isMarkdown(r) { MarkdownView(url: r).id(r) } else { QuickLookView(url: r).id(r) }
            }
        case .content: contentSection
        case .images: imageGrid
        case .git: gitSection
        case .app: appSection
        }
    }

    private var contentSection: some View {
        let s = model.stats
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if s.allocated > 0 { typeBar(s) }
                if !s.largest.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Größte Dateien").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        ForEach(s.largest) { f in
                            Button { reveal(f.url) } label: {
                                HStack(spacing: 6) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: f.url.path)).resizable().frame(width: 16, height: 16)
                                    Text(relative(f.url)).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 8)
                                    Text(Fmt.bytes(f.size)).foregroundStyle(.secondary).monospacedDigit()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).help("Im Panel zeigen")
                        }
                    }
                }
                if !s.entries.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Enthält").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        ForEach(s.entries) { e in
                            Button { reveal(e.url) } label: {
                                HStack(spacing: 6) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: e.url.path)).resizable().frame(width: 16, height: 16)
                                    Text(e.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                        let more = s.directFiles + s.directDirs - s.entries.count
                        if more > 0 { Text("… und \(more) weitere").foregroundStyle(.secondary) }
                    }
                }
            }
            .font(.system(size: 12))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static func percent(_ f: Double) -> String {
        f > 0 && f < 0.01 ? "<1 %" : "\(Int((f * 100).rounded())) %"
    }

    private static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .gray, .secondary]

    /// Gestapelter Balken: Anteil der fünf größten Dateitypen am Ordner
    private func typeBar(_ s: FolderStats) -> some View {
        let sorted = s.byExtension.sorted { $0.value > $1.value }
        var parts = sorted.prefix(5).map { (name: $0.key.isEmpty ? "ohne Endung" : $0.key, size: $0.value) }
        let rest = sorted.dropFirst(5).reduce(Int64(0)) { $0 + $1.value }
        if rest > 0 { parts.append((name: "Rest", size: rest)) }
        if s.hiddenSize > 0 { parts.append((name: "versteckt", size: s.hiddenSize)) }
        let total = max(Double(parts.reduce(Int64(0)) { $0 + $1.size }), 1)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Platz nach Dateityp").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                        Rectangle().fill(Self.palette[i % Self.palette.count])
                            .frame(width: max(2, g.size.width * Double(p.size) / total))
                    }
                }
            }
            .frame(height: 10).clipShape(Capsule())
            FlowLegend(items: parts.enumerated().map { i, p in
                (Self.palette[i % Self.palette.count], "\(p.name) \(Self.percent(Double(p.size) / total))")
            })
        }
    }

    private var imageGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(model.stats.images, id: \.self) { u in
                    Button { reveal(u) } label: {
                        VStack(spacing: 3) {
                            Thumbnail(url: u).frame(width: 92, height: 92)
                            Text(u.lastPathComponent).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                        }
                    }.buttonStyle(.plain).help(u.lastPathComponent)
                }
            }
            .padding(12)
            if model.stats.images.count == FolderStats.maxImages {
                Text("Die ersten \(FolderStats.maxImages) Bilder").font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
            }
        }
    }

    private var gitSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if let g = model.git {
                    HStack(spacing: 6) {
                        GitChip(g: g)
                        Text(g.root.path == url.path ? "Repository" : "in \(g.root.lastPathComponent)")
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Letzte Commits").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(model.commits) { c in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.subject).lineLimit(2)
                        HStack(spacing: 6) {
                            Text(c.hash).font(.system(size: 11, design: .monospaced))
                            Text(c.author)
                            Text(Self.relativeDate.localizedString(for: c.date, relativeTo: Date()))
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
            }
            .font(.system(size: 12))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var appSection: some View {
        if let a = model.app {
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    row("Name", a.name)
                    row("Version", [a.version, a.build.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))
                    row("Kennung", a.bundleID)
                    row("Läuft auf", a.architectures.isEmpty ? nil : a.architectures.joined(separator: ", "))
                    row("Ab macOS", a.minimumOS)
                    row("Signiert von", a.signer)
                    row("Team", a.teamID)
                    row("Signatur", a.signature)
                    row("Copyright", a.copyright)
                }
                .font(.system(size: 12))
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                self.label(label)
                Text(value).foregroundStyle(label == "Signatur" && value != "gültig" ? Color.orange : Color.primary)
            }
        }
    }
}

/// Legende, die bei Platzmangel umbricht
struct FlowLegend: View {
    let items: [(Color, String)]
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { cells }
            VStack(alignment: .leading, spacing: 3) { cells }
        }
        .font(.system(size: 11))
    }
    @ViewBuilder private var cells: some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            HStack(spacing: 4) {
                Circle().fill(item.0).frame(width: 7, height: 7)
                Text(item.1).foregroundStyle(.secondary)
            }
        }
    }
}

/// Vorschaubild über Quick Look
struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05))
            if let image {
                Image(nsImage: image).resizable().scaledToFit().padding(3)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 40, height: 40).opacity(0.5)
            }
        }
        .task(id: url) {
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 92, height: 92),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2,
                                                   representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).nsImage
        }
    }
}
