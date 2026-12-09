import SwiftUI

struct ContentView: View {
    @EnvironmentObject var app: AppModel
    @FocusState private var cmdFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                PaneView(pane: app.panes[0], isActive: app.active == 0)
                Divider()
                PaneView(pane: app.panes[1], isActive: app.active == 1)
            }
            if app.showOutput { OutputView() }
            Divider()
            HStack(spacing: 6) {
                Text("\(app.cur.url.lastPathComponent) $").font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                TextField("Befehl ausführen …  (cd, ls, git …)", text: $app.command)
                    .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                    .focused($cmdFocused)
                    .onSubmit { app.runCommand() }
                    .onExitCommand { cmdFocused = false; NSApp.keyWindow?.makeFirstResponder(nil) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            Text(app.status).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.bottom, 3)
            FKeyBar()
        }
        .frame(minWidth: 900, minHeight: 520)
        .onAppear { app.installKeyMonitor() }
        .onChange(of: app.focusCommand) { _, v in if v { cmdFocused = true; app.focusCommand = false } }
    }
}

struct OutputView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text("Ausgabe").font(.caption.bold())
                Spacer()
                Button("Leeren") { app.output = "" }.buttonStyle(.link).font(.caption)
                Button("Schließen") { app.showOutput = false }.buttonStyle(.link).font(.caption)
            }.padding(.horizontal, 8).padding(.vertical, 3)
            ScrollView {
                Text(app.output).font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.frame(height: 140)
        }
    }
}

struct FKeyBar: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        HStack(spacing: 1) {
            btn("F2", "Umbenennen") { app.rename() }
            btn("F3", "Ansehen") { app.view() }
            btn("F4", "Bearbeiten") { app.edit() }
            btn("F5", "Kopieren") { app.transfer(move: false) }
            btn("F6", "Verschieben") { app.transfer(move: true) }
            btn("F7", "Ordner") { app.makeFolder() }
            btn("F8", "Löschen") { app.trash() }
        }
        .padding(2).background(.bar)
    }
    private func btn(_ k: String, _ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            HStack(spacing: 4) {
                Text(k).foregroundStyle(.red).bold()
                Text(t)
            }.font(.system(size: 12)).frame(maxWidth: .infinity)
        }.buttonStyle(.bordered).controlSize(.small)
    }
}

struct PaneView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: Pane
    let isActive: Bool
    @State private var pathText = ""

    var body: some View {
        VStack(spacing: 0) {
            shortcuts
            TextField("Pfad", text: $pathText)
                .textFieldStyle(.roundedBorder).font(.system(size: 12))
                .padding(.horizontal, 6).padding(.bottom, 4)
                .onSubmit { app.go(pane, to: pathText); pathText = pane.url.path }
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(pane.items.enumerated()), id: \.element.id) { i, item in
                            RowView(item: item, isCursor: i == pane.cursor,
                                    isMarked: pane.marked.contains(item.url), isActive: isActive)
                                .id(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { pane.cursor = i; pane.open() }
                                .onTapGesture {
                                    app.active = pane.index
                                    pane.cursor = i
                                    if NSEvent.modifierFlags.contains(.command) { pane.toggleMark(item) }
                                }
                        }
                    }
                }
                .onChange(of: pane.cursor) { _, c in
                    if pane.items.indices.contains(c) { proxy.scrollTo(pane.items[c].id) }
                }
                .onChange(of: pane.url) { _, _ in
                    if let f = pane.items.first { proxy.scrollTo(f.id, anchor: .top) }
                }
            }
            Divider()
            Text(pane.footer).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 3)
        }
        .overlay(Rectangle().stroke(isActive ? Color.accentColor : .clear, lineWidth: 2))
        .simultaneousGesture(TapGesture().onEnded { app.active = pane.index })
        .onAppear { pathText = pane.url.path }
        .onChange(of: pane.url) { _, u in pathText = u.path }
    }

    private var shortcuts: some View {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fav: [(String, URL)] = [("house", home),
            ("menubar.dock.rectangle", home.appendingPathComponent("Desktop")),
            ("arrow.down.circle", home.appendingPathComponent("Downloads")),
            ("doc", home.appendingPathComponent("Documents")),
            ("square.grid.2x2", URL(fileURLWithPath: "/Applications"))]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(app.volumes, id: \.url) { v in
                    Button { pane.navigate(to: v.url) } label: {
                        Label(v.name, systemImage: "externaldrive")
                    }
                }
                Divider().frame(height: 14)
                ForEach(fav, id: \.1) { f in
                    Button { pane.navigate(to: f.1) } label: { Image(systemName: f.0) }
                        .help(f.1.lastPathComponent)
                }
            }.buttonStyle(.bordered).controlSize(.small).padding(6)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 16)
            col("Name", .name).frame(maxWidth: .infinity, alignment: .leading)
            col("Größe", .size).frame(width: 80, alignment: .trailing)
            col("Geändert", .date).frame(width: 110, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .semibold)).padding(.horizontal, 6).padding(.vertical, 3)
    }

    private func col(_ t: String, _ k: SortKey) -> some View {
        Button { pane.sort(by: k) } label: {
            Text(t + (pane.sortKey == k ? (pane.ascending ? " ▲" : " ▼") : ""))
        }.buttonStyle(.plain)
    }
}

struct RowView: View {
    let item: FileItem
    let isCursor: Bool
    let isMarked: Bool
    let isActive: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.icon(for: item)).resizable().frame(width: 16, height: 16)
            Text(item.name).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.isParent ? "" : (item.isDir && !item.isPackage ? "Ordner" : Fmt.bytes(item.size)))
                .frame(width: 80, alignment: .trailing)
            Text(item.modified.map { Fmt.date.string(from: $0) } ?? "")
                .frame(width: 110, alignment: .trailing)
        }
        .font(.system(size: 12)).monospacedDigit()
        .padding(.horizontal, 6).frame(height: 22)
        .foregroundStyle(isCursor && isActive ? Color.white : (isMarked ? Color.red : Color.primary))
        .background(isCursor ? (isActive ? Color.accentColor : Color.gray.opacity(0.35)) : Color.clear)
        .fontWeight(isMarked ? .semibold : .regular)
    }
}
