import SwiftUI

enum Tool: String, Identifiable {
    case search, rename, compare, checksum, connect
    var id: String { rawValue }
}

@MainActor
final class SearchModel: ObservableObject {
    @Published var results: [URL] = []
    @Published var running = false
    private var task: Task<Void, Never>?

    func start(_ q: SearchQuery) {
        stop()
        results = []
        running = true
        let (stream, cont) = AsyncStream.makeStream(of: URL.self)
        let worker = Task.detached {
            Search.run(q) { cont.yield($0) }
            cont.finish()
        }
        cont.onTermination = { _ in worker.cancel() }
        task = Task {
            for await u in stream { results.append(u) }
            if !Task.isCancelled { running = false }
        }
    }
    func stop() { task?.cancel(); running = false }
}

struct SearchView: View {
    @EnvironmentObject var app: AppModel
    @StateObject private var search = SearchModel()
    @State private var query: SearchQuery
    @State private var selection: URL?
    @FocusState private var focused: Bool

    init(root: URL, includeHidden: Bool) {
        _query = State(initialValue: SearchQuery(root: root, includeHidden: includeHidden))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Suchen in \(ArchiveStore.shared.displayPath(query.root))").font(.headline).lineLimit(1).truncationMode(.middle)
            TextField("Dateiname, z. B. *.txt;bild", text: $query.pattern).focused($focused)
            TextField("Enthält Text (optional)", text: $query.text)
            HStack {
                Toggle("Unterordner", isOn: $query.recursive)
                Toggle("Versteckte", isOn: $query.includeHidden)
                Spacer()
                Text(search.running ? "Suche … \(search.results.count)" : "\(search.results.count) Treffer")
                    .foregroundStyle(.secondary)
            }
            List(search.results, id: \.self, selection: $selection) { u in
                Text(relative(u)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture(count: 2).onEnded { app.reveal(u) })
            }
            HStack {
                Button("Schließen") { app.tool = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Gehe zu Datei") { if let selection { app.reveal(selection) } }.disabled(selection == nil)
                if search.running { Button("Stopp") { search.stop() } }
                Button("Suchen") { selection = nil; search.start(query) }.keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding().frame(width: 640, height: 480)
        .onAppear { focused = true }
        .onDisappear { search.stop() }
    }

    private func relative(_ u: URL) -> String {
        let root = query.root.path
        return u.path.hasPrefix(root + "/") ? String(u.path.dropFirst(root.count + 1)) : u.path
    }
}

struct RenameView: View {
    @EnvironmentObject var app: AppModel
    let urls: [URL]
    @State private var rules = RenameRules()

    var body: some View {
        let plan = MultiRename.plan(urls, rules: rules)
        let blocked = plan.contains { $0.problem != nil }
        VStack(alignment: .leading, spacing: 8) {
            Text("Mehrfach umbenennen (\(urls.count))").font(.headline)
            Grid(alignment: .leading) {
                GridRow { Text("Name"); TextField("[N]", text: $rules.nameMask); Text("Erweiterung"); TextField("[E]", text: $rules.extMask) }
                GridRow { Text("Suchen"); TextField("", text: $rules.search); Text("Ersetzen"); TextField("", text: $rules.replace) }
            }
            HStack {
                Text("Zähler ab"); TextField("", value: $rules.start, format: .number).frame(width: 50)
                Text("Schritt"); TextField("", value: $rules.step, format: .number).frame(width: 50)
                Stepper("Stellen: \(rules.digits)", value: $rules.digits, in: 1...8)
                Spacer()
                Picker("Schreibweise", selection: $rules.letterCase) {
                    ForEach(RenameRules.Case.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
            }
            Text("[N] Name · [E] Erweiterung · [C] Zähler").font(.caption).foregroundStyle(.secondary)
            List(plan) { e in
                HStack {
                    Text(e.url.lastPathComponent).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text(e.newName).frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(e.problem == nil ? Color.primary : Color.red)
                    Text(e.problem ?? "").font(.caption).foregroundStyle(.red).frame(width: 100)
                }.lineLimit(1)
            }
            HStack {
                Button("Abbrechen") { app.tool = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Umbenennen") { app.applyRename(urls, rules: rules) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(blocked || !plan.contains(where: \.changed))
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding().frame(width: 680, height: 480)
    }
}

struct CompareView: View {
    @EnvironmentObject var app: AppModel
    let left: URL, right: URL
    let includeHidden: Bool
    @State private var recursive = true
    @State private var byContent = false
    @State private var diffs: [DirDiff] = []
    @State private var running = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ordner vergleichen").font(.headline)
            Group {
                Text("Links: \(ArchiveStore.shared.displayPath(left))")
                Text("Rechts: \(ArchiveStore.shared.displayPath(right))")
            }.font(.caption).lineLimit(1).truncationMode(.middle)
            HStack {
                Toggle("Unterordner", isOn: $recursive)
                Toggle("Nach Inhalt", isOn: $byContent)
                Spacer()
                Text(problem ?? (running ? "Vergleiche …" : "\(diffs.count) Unterschiede")).foregroundStyle(.secondary).lineLimit(2)
            }
            List(diffs) { d in
                HStack {
                    Text(d.path + (d.isDir ? "/" : "")).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(d.kind.rawValue).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Schließen") { app.tool = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("In Panels markieren") { app.mark(diffs) }.keyboardShortcut(.defaultAction)
                    .disabled(running || diffs.isEmpty)
            }
        }
        .padding().frame(width: 640, height: 480)
        .task(id: [recursive, byContent]) { await compare() }
    }

    private func compare() async {
        running = true; problem = nil; diffs = []
        let (l, r, rec, content, hidden) = (left, right, recursive, byContent, includeHidden)
        let worker = Task.detached {
            try Compare.run(l, r, recursive: rec, byContent: content, includeHidden: hidden)
        }
        do {
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            if Task.isCancelled { return }
            diffs = result
        } catch is CancellationError { return }
        catch { problem = error.localizedDescription }
        running = false
    }
}

// MARK: - Prüfsummen

import CryptoKit

enum HashAlgo: String, CaseIterable, Identifiable {
    case sha256 = "SHA-256", sha1 = "SHA-1", md5 = "MD5"
    var id: String { rawValue }
    /// Länge der Hex-Darstellung – zum Erkennen einer eingefügten Prüfsumme
    var hexLength: Int { switch self { case .sha256: 64; case .sha1: 40; case .md5: 32 } }
}

enum Checksum {
    static func compute(_ url: URL, _ algo: HashAlgo) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        func feed<H: HashFunction>(_ hasher: inout H) throws {
            while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { hasher.update(data: d) }
        }
        switch algo {
        case .sha256: var x = SHA256(); try feed(&x); return hex(x.finalize())
        case .sha1: var x = Insecure.SHA1(); try feed(&x); return hex(x.finalize())
        case .md5: var x = Insecure.MD5(); try feed(&x); return hex(x.finalize())
        }
    }
    static func hex<D: Sequence>(_ d: D) -> String where D.Element == UInt8 { d.map { String(format: "%02x", $0) }.joined() }
}

struct ChecksumView: View {
    @EnvironmentObject var app: AppModel
    let urls: [URL]
    @State private var algo = HashAlgo.sha256
    @State private var results: [URL: String] = [:]
    @State private var expected = ""

    private var wanted: String { expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Prüfsummen (\(urls.count))").font(.headline)
                Spacer()
                Picker("", selection: $algo) { ForEach(HashAlgo.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).fixedSize()
            }
            List(urls, id: \.self) { u in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(u.lastPathComponent).fontWeight(.semibold).lineLimit(1)
                        Spacer()
                        if !wanted.isEmpty, results[u] == wanted {
                            Label("stimmt überein", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        }
                    }
                    Text(results[u] ?? "wird berechnet …")
                        .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .foregroundStyle(results[u] == nil ? Color.secondary : Color.primary)
                }.padding(.vertical, 2)
            }
            TextField("Erwartete Prüfsumme hier einfügen, um zu vergleichen", text: $expected)
                .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
            if !wanted.isEmpty, results.count == urls.count {
                let hit = results.values.contains(wanted)
                Label(hit ? "Übereinstimmung gefunden" : "Keine Datei hat diese Prüfsumme",
                      systemImage: hit ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(hit ? .green : .red)
            }
            HStack {
                Button("Schließen") { app.tool = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Kopieren") {
                    let text = urls.compactMap { u in results[u].map { "\($0)  \(u.lastPathComponent)" } }.joined(separator: "\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .disabled(results.count < urls.count)
            }
        }
        .padding().frame(width: 640, height: 420)
        .onAppear {
            // Liegt eine Prüfsumme in der Zwischenablage, gleich vergleichen
            let clip = (NSPasteboard.general.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if clip.allSatisfy(\.isHexDigit), let a = HashAlgo.allCases.first(where: { $0.hexLength == clip.count }) {
                algo = a; expected = clip
            }
        }
        .task(id: algo) {
            results = [:]
            let a = algo
            for u in urls {
                let r = await Task.detached { (try? Checksum.compute(u, a)) ?? "Datei nicht lesbar" }.value
                if Task.isCancelled { return }
                results[u] = r
            }
        }
    }
}

// MARK: - Mit Server verbinden

struct ConnectView: View {
    @EnvironmentObject var app: AppModel
    let target: Pane
    @State private var host = RemoteHost(destination: "")
    @State private var port = ""
    @State private var connecting = false
    @State private var problem: String?
    private let configHosts = RemoteHost.configHosts()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Mit SFTP-Server verbinden", systemImage: "network").font(.headline)
            Text("Die Anmeldung läuft über dein ssh: ~/.ssh/config, Schlüssel und ssh-agent. Passwörter fragt ein Dialog ab – MacCommander speichert sie nicht.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Server")
                    TextField("benutzer@server oder Alias aus ~/.ssh/config", text: $host.destination)
                }
                GridRow { Text("Port"); TextField("22", text: $port).frame(width: 80) }
                GridRow { Text("Ordner"); TextField("optional, z. B. /var/www", text: optional(\.path)) }
                GridRow {
                    Text("Schlüssel")
                    HStack {
                        TextField("optional, z. B. ~/.ssh/id_ed25519", text: optional(\.identity))
                        Button("Wählen …") { pickKey() }
                    }
                }
                GridRow { Text("ssh-Optionen"); TextField("optional, z. B. -o ProxyJump=bastion", text: optional(\.options)) }
            }
            if !app.recentHosts.isEmpty || !configHosts.isEmpty {
                Text("Schnellauswahl").font(.subheadline.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(app.recentHosts) { h in
                            Button { fill(h) } label: { Label(h.title + (h.path.map { " " + $0 } ?? ""), systemImage: "clock") }
                        }
                        ForEach(configHosts, id: \.self) { name in
                            Button { fill(RemoteHost(destination: name)) } label: { Label(name, systemImage: "server.rack") }
                        }
                    }
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Abbrechen") { app.tool = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if connecting { ProgressView().controlSize(.small); Text("Verbinde …").foregroundStyle(.secondary) }
                Button("Verbinden") { connect() }.keyboardShortcut(.defaultAction).disabled(!valid || connecting)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding().frame(width: 560, height: 430)
    }

    private var destination: String { host.destination.trimmingCharacters(in: .whitespaces) }
    /// Kein führendes „-“ (wäre eine ssh-Option) und keine Leerzeichen
    private var valid: Bool { !destination.isEmpty && !destination.hasPrefix("-") && !destination.contains(" ") }

    private func optional(_ key: WritableKeyPath<RemoteHost, String?>) -> Binding<String> {
        Binding(get: { host[keyPath: key] ?? "" }, set: { host[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    private func fill(_ h: RemoteHost) {
        host = h
        port = h.port.map(String.init) ?? ""
        problem = nil
    }

    private func pickKey() {
        let panel = NSOpenPanel()
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let u = panel.url { host.identity = u.path }
    }

    private func connect() {
        var h = host
        h.destination = destination
        h.port = Int(port.trimmingCharacters(in: .whitespaces))
        connecting = true
        problem = nil
        Task {
            do {
                try await app.connect(h, into: target)
                app.tool = nil
            } catch { problem = error.localizedDescription }
            connecting = false
        }
    }
}
