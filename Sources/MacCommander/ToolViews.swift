import SwiftUI

enum Tool: String, Identifiable {
    case search, rename, compare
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
