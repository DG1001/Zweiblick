import SwiftUI
import Quartz
import UniformTypeIdentifiers

// MARK: - Fenster

struct ContentView: View {
    @EnvironmentObject var app: AppModel
    @FocusState private var cmdFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if app.side == .terminal && app.terminalWide {
                    TerminalPane(session: app.terminal)
                } else {
                    slot(0)
                    Divider()
                    slot(1)
                }
            }
            if app.showOutput { OutputView() }
            Divider()
            commandLine
            Divider()
            FKeyBar()
        }
        .frame(minWidth: 960, minHeight: 560)
        .navigationTitle(app.cur.title)
        .navigationSubtitle(app.cur.displayPath)
        .toolbar { toolbar }
        .sheet(item: $app.tool) { tool in
            Group {
                switch tool {
                case .search: SearchView(root: app.cur.url, includeHidden: app.cur.showHidden)
                case .rename: RenameView(urls: app.renameSources)
                case .compare: CompareView(left: app.panes[0].url, right: app.panes[1].url, includeHidden: app.cur.showHidden)
                case .checksum: ChecksumView(urls: app.checksumSources)
                case .connect: ConnectView(target: app.cur)
                }
            }.environmentObject(app)
        }
        .onAppear {
            app.installKeyMonitor()
            // sonst startet der Cursor in einem Eingabefeld und die Tasten wirken nicht
            DispatchQueue.main.async { NSApp.windows.first?.makeFirstResponder(nil) }
        }
        .onChange(of: app.focusCommand) { _, v in if v { cmdFocused = true; app.focusCommand = false } }
    }

    /// Mit ⌃Q zeigt das inaktive Panel eine Vorschau der Datei unter dem Cursor
    @ViewBuilder private func slot(_ i: Int) -> some View {
        if let side = app.side, app.active != i {
            switch side {
            case .preview: PreviewPane(pane: app.cur)
            case .terminal: TerminalPane(session: app.terminal)
            }
        } else if app.previewBelow && app.side != .preview {
            // neben einer Vorschau im anderen Panel wäre die zweite doppelt
            ListWithPreview(pane: app.panes[i], isActive: app.active == i)
        } else {
            PaneView(pane: app.panes[i], isActive: app.active == i)
        }
    }

    private var commandLine: some View {
        HStack(spacing: 6) {
            Image(systemName: app.cur.isRemote ? "network" : "chevron.right")
                .font(.system(size: 10, weight: .heavy)).foregroundStyle(.tint)
            Text("\(app.cur.title) $").lineLimit(1).font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary).fixedSize()
            TextField(app.cur.isRemote ? "Befehl auf dem Server ausführen …  ⌘J" : "Befehl ausführen …  (cd, ls, git …)  ⌘J",
                      text: $app.command)
                .textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                .focused($cmdFocused)
                .onSubmit { app.runCommand() }
                .onExitCommand { cmdFocused = false; NSApp.keyWindow?.makeFirstResponder(nil) }
            if app.transferring {
                ProgressView().controlSize(.small)
                Button("Abbrechen") { app.cancelRunning() }.controlSize(.small)
            }
            Text(app.status).font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 380, alignment: .trailing)
        }
        .padding(.horizontal, 10).frame(height: 28)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { app.cur.goBack() } label: { Label("Zurück", systemImage: "chevron.left") }
                .disabled(app.cur.back.isEmpty).help("Zurück (⌘[)")
            Button { app.cur.goForward() } label: { Label("Vorwärts", systemImage: "chevron.right") }
                .disabled(app.cur.forward.isEmpty).help("Vorwärts (⌘])")
            Button { app.cur.goUp() } label: { Label("Übergeordneter Ordner", systemImage: "arrow.up") }
                .help("Übergeordneter Ordner (⌫)")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { app.openConnect() } label: { Label("Server", systemImage: "network") }
                .help("Mit SFTP-Server verbinden (⌘K)")
            Button { app.toggleQuickView() } label: {
                Label("Vorschau", systemImage: app.quickView ? "eye.square.fill" : "eye.square")
            }.help("Vorschau im anderen Panel (⌃Q)")
            Button { app.toggleHidden() } label: {
                Label("Versteckte Dateien", systemImage: app.cur.showHidden ? "eye" : "eye.slash")
            }.help("Versteckte Dateien ein/aus (⌘⇧.)")
            Button { app.swapPanels() } label: { Label("Panels tauschen", systemImage: "arrow.left.arrow.right") }
                .help("Panels tauschen (⌘U)")
            Button { app.openCompare() } label: { Label("Vergleichen", systemImage: "rectangle.split.2x1") }
                .help("Ordner vergleichen (⇧F2)")
            Button { app.toggleTerminal() } label: {
                Label("Terminal", systemImage: app.side == .terminal ? "terminal.fill" : "terminal")
            }.help("Terminal im anderen Panel (⌥⌘J) – ⌥⌘T öffnet die Terminal-App")
            Button { app.openSearch() } label: { Label("Suchen", systemImage: "magnifyingglass") }
                .help("Suchen (⌥F7 / ⌘F)")
        }
    }
}

struct OutputView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Label("Ausgabe", systemImage: "text.alignleft").font(.caption.bold())
                Spacer()
                Button("Leeren") { app.output = "" }.buttonStyle(.link).font(.caption)
                Button("Schließen") { app.showOutput = false }.buttonStyle(.link).font(.caption)
            }.padding(.horizontal, 10).padding(.vertical, 4)
            ScrollViewReader { proxy in
                ScrollView {
                    Text(app.output).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: app.output) { _, _ in proxy.scrollTo("end") }
            }
            .frame(height: 140)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

// MARK: - F-Tastenleiste

struct FKeyBar: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        let shift = app.mods.contains(.shift), opt = app.mods.contains(.option)
        let prefix = shift ? "⇧" : (opt ? "⌥" : "")
        HStack(spacing: 4) {
            ForEach(2...8, id: \.self) { n in
                let a = action(n, shift: shift, opt: opt)
                FKeyButton(key: prefix + "F\(n)", title: a?.0 ?? "", action: a?.1)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(.bar)
    }

    /// Belegung wie im Total Commander; mit ⇧ bzw. ⌥ die Zweitbelegung
    private func action(_ n: Int, shift: Bool, opt: Bool) -> (String, () -> Void)? {
        let remote = app.cur.isRemote || app.other.isRemote
        switch (n, shift, opt) {
        case (2, true, _): return ("Vergleichen", app.openCompare)
        case (4, true, _): return ("Neue Datei", app.newFile)
        case (5, _, true): return ("Packen", app.pack)
        case (7, _, true): return ("Suchen", app.openSearch)
        case (_, true, _), (_, _, true): return nil
        case (2, _, _): return ("Umbenennen", app.rename)
        case (3, _, _): return ("Ansehen", app.view)
        case (4, _, _): return ("Bearbeiten", app.edit)
        case (5, _, _):
            let t = app.cur.isRemote ? "Herunterladen" : (app.other.isRemote ? "Hochladen" : "Kopieren")
            return (t, { app.transfer(move: false) })
        case (6, _, _): return ("Verschieben", { app.transfer(move: true) })
        case (7, _, _): return ("Ordner", app.makeFolder)
        case (8, _, _): return (remote && app.cur.isRemote ? "Endgültig löschen" : "Löschen", app.trash)
        default: return nil
        }
    }
}

struct FKeyButton: View {
    let key: String
    let title: String
    let action: (() -> Void)?
    @State private var hover = false

    var body: some View {
        Button { action?() } label: {
            HStack(spacing: 6) {
                Text(key).font(.system(size: 10, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(action == nil ? Color.secondary.opacity(0.35) : Color.accentColor))
                Text(title).font(.system(size: 12)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(Color.primary.opacity(hover && action != nil ? 0.09 : 0.035)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .onHover { hover = $0 }
    }
}

// MARK: - Panel

struct PaneView: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: Pane
    let isActive: Bool
    @State private var dropTarget = false

    /// Git-Spalte nur in Repositories
    private var columns: [Column] { app.columns.filter { $0 != .git || pane.git != nil } }

    var body: some View {
        VStack(spacing: 0) {
            PlacesBar(pane: pane)
            if pane.tabs.count > 1 { tabBar }
            PathBar(pane: pane, isActive: isActive)
            header
            Divider()
            if let f = pane.filter { filterBar(f) }
            list
            Divider()
            footer
        }
        .overlay(alignment: .top) {
            Rectangle().fill(isActive ? Color.accentColor : Color.clear).frame(height: 2)
        }
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 3).padding(3)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            app.handleDrop(providers, onto: pane); return true
        }
        .simultaneousGesture(TapGesture().onEnded { app.active = pane.index })
    }

    private func filterBar(_ f: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(.tint)
            Text(f.isEmpty ? "Tippen zum Filtern …" : f)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(f.isEmpty ? Color.secondary : Color.primary)
            Spacer()
            Text("\(pane.items.filter { !$0.isParent }.count) Treffer").font(.system(size: 11)).foregroundStyle(.secondary)
            Button { pane.filter = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Filter beenden (Esc)")
        }
        .padding(.horizontal, 10).frame(height: 24)
        .background(Color.accentColor.opacity(0.12))
    }

    private var list: some View {
        let cols = columns
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(pane.items.enumerated()), id: \.element.id) { i, item in
                        RowView(item: item, index: i, isCursor: i == pane.cursor,
                                isMarked: pane.marked.contains(item.url), isActive: isActive,
                                dirSize: pane.dirSizes[item.url], columns: cols, widths: app.widths,
                                fontSize: app.fontSize, git: pane.gitStates[item.name])
                            .id(item.id)
                            .contentShape(Rectangle())
                            .onTapGesture { click(i, item) }
                            .onHover { inside in   // Ziehen übernimmt DragOut (AppKit)
                                if inside { DragOut.shared.hovered = (pane, i) }
                                else if DragOut.shared.hovered?.pane === pane && DragOut.shared.hovered?.index == i {
                                    DragOut.shared.hovered = nil
                                }
                            }
                            .contextMenu { menu(i, item) }
                    }
                }
                .padding(.vertical, 2)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .onChange(of: pane.cursor) { _, c in
                if pane.items.indices.contains(c) { proxy.scrollTo(pane.items[c].id) }
            }
            .onChange(of: pane.url) { _, _ in
                DispatchQueue.main.async {
                    if pane.items.indices.contains(pane.cursor) { proxy.scrollTo(pane.items[pane.cursor].id, anchor: .center) }
                }
            }
        }
    }

    /// Ein Klick setzt den Cursor sofort; der zweite Klick eines Doppelklicks öffnet
    private func click(_ i: Int, _ item: FileItem) {
        // Tastatur zurück an die Liste (auch wenn das Fenster gerade nicht vorn ist)
        (NSApp.keyWindow ?? NSApp.mainWindow)?.makeFirstResponder(nil)
        app.active = pane.index
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) { pane.markRange(to: i) }
        else if flags.contains(.command) { pane.toggleMark(item) }
        pane.cursor = i
        if NSApp.currentEvent?.clickCount == 2, !flags.contains(.shift), !flags.contains(.command) { pane.open() }
    }

    /// Kontextmenü wirkt auf die Markierung, wenn der Eintrag dazugehört, sonst nur auf ihn
    private func prepare(_ i: Int, _ item: FileItem) {
        app.active = pane.index
        pane.cursor = i
        if !pane.marked.contains(item.url) { pane.marked = [] }
    }

    @ViewBuilder
    private func menu(_ i: Int, _ item: FileItem) -> some View {
        if item.isParent {
            Button("Übergeordneter Ordner") { pane.goUp() }
        } else if pane.isRemote {
            Button("Öffnen") { prepare(i, item); pane.open() }
            Button("Übersicht") { prepare(i, item); app.view() }
            Button("Pfad kopieren") { prepare(i, item); app.copyPaths() }
            Divider()
            Button("Herunterladen ins andere Panel") { prepare(i, item); app.transfer(move: false) }
            Button("Umbenennen …") { prepare(i, item); app.rename() }
            Divider()
            Button("Endgültig löschen …", role: .destructive) { prepare(i, item); app.trash() }
        } else {
            Button("Öffnen") { prepare(i, item); pane.open() }
            if !item.isEnterable {
                Menu("Öffnen mit") {
                    ForEach(AppsCache.apps(for: item.url), id: \.self) { a in
                        Button(FileManager.default.displayName(atPath: a.path)) {
                            NSWorkspace.shared.open([item.url], withApplicationAt: a,
                                                    configuration: NSWorkspace.OpenConfiguration())
                        }
                    }
                }
            }
            Button("Übersicht") { prepare(i, item); app.view() }
            Button("Im Finder zeigen") { prepare(i, item); app.revealInFinder() }
            Button("Pfad kopieren") { prepare(i, item); app.copyPaths() }
            if !item.isDir { Button("Prüfsumme …") { prepare(i, item); app.openChecksum() } }
            Menu("Tags") {
                ForEach(Tags.menuOrder, id: \.self) { idx in
                    Button(Tags.names[idx]) { prepare(i, item); app.toggleTag(idx) }
                }
                Divider()
                Button("Alle entfernen") { prepare(i, item); app.clearTags() }
            }
            Divider()
            Button(app.other.isRemote ? "Hochladen ins andere Panel" : "Ins andere Panel kopieren") {
                prepare(i, item); app.transfer(move: false)
            }
            Button("Ins andere Panel verschieben") { prepare(i, item); app.transfer(move: true) }
            Button("Umbenennen …") { prepare(i, item); app.rename() }
            Button("Als ZIP packen …") { prepare(i, item); app.pack() }
            Divider()
            Button("In den Papierkorb", role: .destructive) { prepare(i, item); app.trash() }
        }
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(pane.tabs.enumerated()), id: \.offset) { i, t in
                    let sel = i == pane.tabIndex
                    HStack(spacing: 5) {
                        Image(systemName: (sel ? pane.isRemote : t.remote != nil) ? "server.rack" : "folder.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(sel ? Color.accentColor : Color.secondary)
                        Text(sel ? pane.title : t.title).lineLimit(1)
                        Button { pane.closeTab(i) } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        }.buttonStyle(.plain).foregroundStyle(.secondary).help("Tab schließen")
                    }
                    .font(.system(size: 11, weight: sel ? .semibold : .regular))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .fill(sel ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
                    .contentShape(Rectangle())
                    .onTapGesture { app.active = pane.index; pane.selectTab(i) }
                }
                Button { app.active = pane.index; pane.newTab() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless).help("Neuer Tab (⌘T)")
            }.padding(.horizontal, 6)
        }.padding(.bottom, 5)
    }

    private var header: some View {
        HStack(spacing: 6) {
            sortButton("Name", .name).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, app.fontSize + 10)
            ForEach(columns) { c in
                Group {
                    if let k = c.sortKey { sortButton(c.title, k) } else { Text(c.title) }
                }
                .lineLimit(1)
                .frame(width: app.width(c), alignment: c.trailing ? .trailing : .leading)
                .overlay(alignment: .leading) {
                    ColumnResizer(width: app.width(c)) { app.setWidth(c, $0) }.offset(x: -7)
                }
            }
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 8).frame(height: 22)
        .contentShape(Rectangle())
        .contextMenu {
            ForEach(Column.allCases) { c in
                Toggle(c.title, isOn: Binding(get: { app.columns.contains(c) }, set: { _ in app.toggleColumn(c) }))
            }
            Divider()
            Button("Standardspalten") { app.resetColumns() }
        }
        .help("Rechtsklick: Spalten wählen · Ränder ziehen: Breite ändern")
    }

    private func sortButton(_ t: String, _ k: SortKey) -> some View {
        Button { pane.sort(by: k) } label: {
            HStack(spacing: 3) {
                Text(t).foregroundStyle(pane.sortKey == k ? Color.primary : Color.secondary)
                if pane.sortKey == k {
                    Image(systemName: pane.ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                }
            }
        }.buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(pane.footer).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(pane.error == nil ? Color.secondary : Color.orange)
            Spacer(minLength: 4)
            if let g = pane.git { GitChip(g: g) }
            if let v = pane.volume, !pane.isArchive {
                ProgressView(value: Double(v.total - v.free), total: Double(v.total))
                    .progressViewStyle(.linear).frame(width: 54).controlSize(.mini)
                    .tint(Double(v.free) / Double(v.total) < 0.1 ? .orange : .accentColor)
                Text("\(Fmt.bytes(v.free)) frei").foregroundStyle(.secondary).fixedSize()
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 8).frame(height: 22)
    }
}

/// Griff zwischen zwei Spaltenköpfen; Ziehen nach links verbreitert die Spalte
struct ColumnResizer: View {
    let width: CGFloat
    let set: (CGFloat) -> Void
    @State private var start: CGFloat?

    var body: some View {
        Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1, height: 12)
            .frame(width: 10, height: 20)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    if start == nil { start = width }
                    set((start ?? width) - v.translation.width)
                }
                .onEnded { _ in start = nil })
    }
}

// MARK: - Dateiliste mit Vorschau darunter

/// Oben die Dateiliste, unten die Vorschau der Datei unter dem Cursor – die Trennlinie lässt sich ziehen
struct ListWithPreview: View {
    @EnvironmentObject var app: AppModel
    let pane: Pane
    let isActive: Bool
    @State private var start: CGFloat?

    /// Unterhalb dieser Höhe wäre beides zu knapp – dann nur die Liste
    static let minHeight: CGFloat = 400

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            if h < Self.minHeight {
                PaneView(pane: pane, isActive: isActive)
            } else {
                // Liste: Ortsleiste, Pfad, Kopf und Fußzeile brauchen schon gut 110 pt
                let listH = min(max(h * app.previewSplit, 230), h - 150)
                VStack(spacing: 0) {
                    PaneView(pane: pane, isActive: isActive).frame(height: listH)
                    handle(total: h, listH: listH)
                    PreviewPane(pane: pane, below: true)
                }
            }
        }
    }

    private func handle(total: CGFloat, listH: CGFloat) -> some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
            .frame(maxWidth: .infinity).frame(height: 7)
            .background(Color(nsColor: .windowBackgroundColor))
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    if start == nil { start = listH }
                    app.previewSplit = min(max(((start ?? listH) + v.translation.height) / total, 0.2), 0.85)
                }
                .onEnded { _ in start = nil })
            .onTapGesture(count: 2) { app.previewSplit = 0.55 }
            .help("Ziehen ändert die Höhe, Doppelklick setzt sie zurück")
    }
}

// MARK: - Vorschau im anderen Panel

struct PreviewPane: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: Pane
    /// Unter der eigenen Liste statt im anderen Panel
    var below = false
    /// Markdown formatiert oder als Text – bleibt zwischen Programmstarts erhalten
    @AppStorage("markdownFormatted") private var formatted = true
    /// Was die Vorschau gerade zeigt – folgt dem Cursor leicht verzögert, damit schnelles Blättern flüssig bleibt
    @State private var shown: FileItem?

    private var target: FileItem? {
        guard let c = pane.current, !c.isParent else { return nil }
        return c
    }

    /// Bei geänderten Git-Dateien zuerst den Diff zeigen – bleibt zwischen Programmstarts erhalten
    @AppStorage("previewDiff") private var preferDiff = true

    /// Der angezeigte Eintrag mit frischen Daten (Größe, Datum), solange der Cursor darauf steht
    private var live: FileItem? { target?.url == shown?.url ? target : shown }

    private var isMarkdown: Bool {
        guard let c = shown, !c.isDir, c.url.isFileURL else { return false }
        return Markdown.isMarkdown(c.url)
    }

    private var gitState: GitState? { shown.flatMap { pane.gitStates[$0.name] } }

    /// Datei hat nicht committete Änderungen, die sich als Diff zeigen lassen
    private var hasDiff: Bool {
        guard let c = shown, !c.isDir, c.url.isFileURL, let g = gitState else { return false }
        return g != .untracked && g != .deleted
    }

    enum Mode: Hashable { case content, formatted, text, diff }

    private var mode: Mode {
        if hasDiff && preferDiff { return .diff }
        if isMarkdown { return formatted ? .formatted : .text }
        return .content
    }

    private var modeBinding: Binding<Mode> {
        Binding(get: { mode }, set: { m in
            switch m {
            case .diff: preferDiff = true
            case .formatted: preferDiff = false; formatted = true
            case .text: preferDiff = false; formatted = false
            case .content: preferDiff = false
            }
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "eye").foregroundStyle(.tint)
                Text("Vorschau").font(.system(size: 12, weight: .semibold))
                Spacer()
                if isMarkdown || hasDiff {
                    Picker("", selection: modeBinding) {
                        if isMarkdown {
                            Text("Formatiert").tag(Mode.formatted)
                            Text("Text").tag(Mode.text)
                        } else {
                            Text("Inhalt").tag(Mode.content)
                        }
                        if hasDiff { Text("Diff").tag(Mode.diff) }
                    }
                    .pickerStyle(.segmented).controlSize(.small).fixedSize()
                    .help(hasDiff ? "Inhalt oder nicht committete Änderungen (Diff) zeigen"
                                  : "Markdown formatiert oder als reinen Text zeigen")
                }
                Button { below ? app.togglePreviewBelow() : app.toggleQuickView() } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(below ? "Vorschau unter der Liste ausblenden (⌃⇧Q)" : "Vorschau schließen (⌃Q)")
            }
            .padding(.horizontal, 10).frame(height: below ? 26 : 30)
            Divider()
            if let item = target {
                info(item)
                Divider()
                if let item = live {
                    if item.url.isFileURL {
                        if item.isDir {
                            FolderPreview(pane: pane, item: item).id(item.url)
                        } else if mode == .diff {
                            DiffView(url: item.url,
                                     stamp: "\(item.url.path)|\(item.modified?.timeIntervalSince1970 ?? 0)|\(item.size)|\(gitState?.rawValue ?? "")")
                                .id(item.url)
                        } else if mode == .formatted {
                            MarkdownView(url: item.url).id(item.url)
                        } else if let lang = Highlight.language(for: item.url), item.size <= Highlight.maxBytes {
                            // Quelltext mit Syntax-Highlighting (auch Markdown in der Ansicht „Text“)
                            CodeView(url: item.url, language: lang,
                                     stamp: "\(item.url.path)|\(item.modified?.timeIntervalSince1970 ?? 0)|\(item.size)")
                                .id(item.url)
                        } else {
                            QuickLookView(url: item.url).id(item.url)
                        }
                    } else {
                        placeholder("Serverdateien zeigt F3 nach dem Laden", icon: "network")
                    }
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                placeholder(below ? "Datei in der Liste auswählen" : "Datei im anderen Panel auswählen",
                            icon: "doc.viewfinder")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .task(id: target?.url) {
            // erste Anzeige sofort, danach erst wenn der Cursor kurz stehen bleibt
            if shown != nil, target != nil { try? await Task.sleep(nanoseconds: 120_000_000) }
            if !Task.isCancelled { shown = target }
        }
    }

    private func info(_ item: FileItem) -> some View {
        let kind = item.url.isFileURL
            ? (try? item.url.resourceValues(forKeys: [.localizedTypeDescriptionKey]))?.localizedTypeDescription : nil
        return HStack(spacing: 10) {
            Image(nsImage: item.url.isFileURL ? NSWorkspace.shared.icon(forFile: item.url.path) : IconCache.icon(for: item))
                .resizable().frame(width: below ? 28 : 36, height: below ? 28 : 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 13, weight: .semibold)).lineLimit(2).truncationMode(.middle)
                Text([kind, item.isDir ? nil : Fmt.bytes(item.size), item.modified.map { Fmt.date.string(from: $0) }]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if let g = pane.gitStates[item.name] {
                    Text("Git: \(g.label)").font(.system(size: 11, weight: .medium)).foregroundStyle(g.color)
                }
            }
            Spacer()
        }
        .padding(below ? 7 : 10)
    }

    private func placeholder(_ text: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 34)).foregroundStyle(.tertiary)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Eingebettete Quick-Look-Vorschau (Bilder, PDF, Text, Audio, Video …)
struct QuickLookView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .normal)!
        v.autostarts = false
        v.shouldCloseWithWindow = true
        v.previewItem = url as NSURL
        return v
    }

    func updateNSView(_ v: QLPreviewView, context: Context) {
        if (v.previewItem as? NSURL) as URL? != url { v.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ v: QLPreviewView, coordinator: ()) { v.close() }
}

// MARK: - Orte, Server & Favoriten

struct PlacesBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: Pane

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let places: [(String, String, URL)] = [
        ("Benutzerordner", "house", home),
        ("Schreibtisch", "menubar.dock.rectangle", home.appendingPathComponent("Desktop")),
        ("Dokumente", "doc", home.appendingPathComponent("Documents")),
        ("Downloads", "arrow.down.circle", home.appendingPathComponent("Downloads")),
        ("Programme", "square.grid.2x2", URL(fileURLWithPath: "/Applications")),
    ]

    var body: some View {
        HStack(spacing: 2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    if let r = pane.remote {
                        PlaceButton(title: r.host.title, icon: "server.rack", showTitle: true, selected: true) {
                            app.active = pane.index
                            pane.navigate(to: r.url(r.home))
                        }
                        Button { app.disconnect(pane) } label: { Image(systemName: "eject.fill").font(.system(size: 10)) }
                            .buttonStyle(.borderless).help("Verbindung trennen")
                        Divider().frame(height: 14).padding(.horizontal, 4)
                    }
                    ForEach(app.volumes, id: \.url) { v in
                        let selected = !pane.isRemote && pane.url.path.hasPrefix(v.url.path)
                            && (v.url.path != "/" || !pane.url.path.hasPrefix("/Volumes/"))
                        PlaceButton(title: v.name, icon: v.url.path == "/" ? "internaldrive" : "externaldrive",
                                    showTitle: true, selected: selected) { go(v.url) }
                    }
                    Divider().frame(height: 14).padding(.horizontal, 4)
                    ForEach(Self.places, id: \.2) { p in
                        PlaceButton(title: p.0, icon: p.1, showTitle: false, selected: !pane.isRemote && pane.url == p.2) { go(p.2) }
                    }
                    PlaceButton(title: "Mit Server verbinden … (⌘K)", icon: "network", showTitle: false, selected: false) {
                        app.active = pane.index
                        app.openConnect()
                    }
                }
            }
            favoritesMenu
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
    }

    private func go(_ u: URL) {
        app.active = pane.index
        pane.navigate(to: u)
    }

    private var favoritesMenu: some View {
        Menu {
            ForEach(app.favorites, id: \.self) { u in
                Button(u.path == "/" ? "/" : u.lastPathComponent) { go(u) }
            }
            if !app.favorites.isEmpty { Divider() }
            Button("Aktuellen Ordner hinzufügen") { app.active = pane.index; app.addFavorite() }
            if !app.favorites.isEmpty {
                Menu("Entfernen") {
                    ForEach(app.favorites, id: \.self) { u in Button(u.path) { app.removeFavorite(u) } }
                }
            }
        } label: {
            Image(systemName: "star")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Favoriten (⌘D fügt den aktuellen Ordner hinzu)")
    }
}

struct PlaceButton: View {
    let title: String
    let icon: String
    let showTitle: Bool
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                if showTitle { Text(title).lineLimit(1) }
            }
            .font(.system(size: 11))
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 7).frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(hover ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: - Pfadleiste

struct PathBar: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var pane: Pane
    let isActive: Bool
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            if pane.editingPath {
                Image(systemName: pane.isRemote ? "server.rack" : "folder").foregroundStyle(.secondary)
                TextField("Pfad", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if text != editText { app.go(pane, to: text) }
                        finish()
                    }
                    .onExitCommand { finish() }
                    .onAppear { text = editText; focused = true }
                    .onChange(of: focused) { _, f in if !f { pane.editingPath = false } }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        let crumbs = pane.crumbs
                        ForEach(Array(crumbs.enumerated()), id: \.element.id) { i, c in
                            if i > 0 {
                                Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                                    .padding(.horizontal, 1)
                            }
                            CrumbButton(crumb: c, isLast: i == crumbs.count - 1) {
                                app.active = pane.index
                                pane.navigate(to: c.url)
                            }
                        }
                    }
                }
                .defaultScrollAnchor(.trailing)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                             .init(color: .black, location: 1)], startPoint: .leading, endPoint: .trailing))
                Button { app.active = pane.index; pane.editingPath = true } label: {
                    Image(systemName: "character.cursor.ibeam")
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Pfad eingeben (⌘L)")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(isActive ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .stroke(pane.editingPath ? Color.accentColor : Color.clear, lineWidth: 1.5))
        .padding(.horizontal, 6).padding(.bottom, 5)
    }

    /// Beim Eintippen auf Servern nur der Serverpfad
    private var editText: String { pane.isRemote ? pane.url.path : pane.displayPath }

    private func finish() {
        pane.editingPath = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
}

/// Branch, Vor/Zurück und Anzahl Änderungen eines Git-Repositorys
struct GitChip: View {
    let g: GitInfo
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.branch")
            Text(g.branch.isEmpty ? "–" : g.branch).lineLimit(1)
            if g.ahead > 0 { Text("↑\(g.ahead)") }
            if g.behind > 0 { Text("↓\(g.behind)") }
            if g.changes > 0 { Text("●\(g.changes)").foregroundStyle(.orange) }
        }
        .font(.system(size: 11, weight: .medium))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
        .fixedSize()
        .help("Git-Repository \(g.root.path)\n\(g.changes) geänderte Dateien")
    }
}

struct CrumbButton: View {
    let crumb: Crumb
    let isLast: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let icon = crumb.icon { Image(systemName: icon).font(.system(size: 11)) }
                Text(crumb.title).lineLimit(1)
            }
            .fontWeight(isLast ? .semibold : .regular)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(hover ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(crumb.url.path)
    }
}

// MARK: - Zeile

extension GitState {
    var color: Color {
        switch self {
        case .modified: .orange
        case .added: .green
        case .untracked: .teal
        case .renamed: .blue
        case .deleted, .conflict: .red
        }
    }
}

struct RowView: View {
    let item: FileItem
    let index: Int
    let isCursor: Bool
    let isMarked: Bool
    let isActive: Bool
    let dirSize: Int64?
    let columns: [Column]
    let widths: [Column: CGFloat]
    let fontSize: CGFloat
    let git: GitState?

    private var highlighted: Bool { isCursor && isActive }

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.icon(for: item)).resizable().frame(width: fontSize + 4, height: fontSize + 4)
                .overlay(alignment: .bottomLeading) {
                    if item.isSymlink {
                        Image(systemName: "arrow.up.right.circle.fill").font(.system(size: 8))
                            .foregroundStyle(.white, .black.opacity(0.75)).offset(x: -2, y: 2)
                    }
                }
                .opacity(item.isHidden ? 0.5 : 1)
            HStack(spacing: 4) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(nameColor).opacity(item.isHidden && !highlighted ? 0.6 : 1)
                tagDots
                if isMarked {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: fontSize - 2))
                        .foregroundStyle(highlighted ? Color.white : Color.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(columns) { c in
                cell(c).lineLimit(1)
                    .frame(width: widths[c] ?? c.defaultWidth, alignment: c.trailing ? .trailing : .leading)
            }
        }
        .font(.system(size: fontSize)).monospacedDigit()
        .fontWeight(isMarked ? .semibold : .regular)
        .padding(.horizontal, 8).frame(height: (fontSize * 1.85).rounded())
        .background(background)
    }

    @ViewBuilder private var tagDots: some View {
        let colors = item.tags.compactMap(Tags.color(for:))
        if !colors.isEmpty {
            HStack(spacing: -3) {
                ForEach(Array(colors.prefix(3).enumerated()), id: \.offset) { _, c in
                    Circle().fill(Color(nsColor: c)).frame(width: 8, height: 8)
                        .overlay(Circle().stroke(highlighted ? Color.white : Color(nsColor: .controlBackgroundColor), lineWidth: 1))
                }
            }
        }
    }

    @ViewBuilder private func cell(_ c: Column) -> some View {
        switch c {
        case .ext: Text(item.isDir ? "" : item.ext).foregroundStyle(secondaryColor)
        case .size: sizeText
        case .date: Text(item.modified.map { Fmt.date.string(from: $0) } ?? "").foregroundStyle(secondaryColor)
        case .created: Text(item.created.map { Fmt.date.string(from: $0) } ?? "").foregroundStyle(secondaryColor)
        case .perms: Text(item.permissions).font(.system(size: fontSize - 1, design: .monospaced)).foregroundStyle(secondaryColor)
        case .git:
            Text(git?.rawValue ?? "").font(.system(size: fontSize - 1, weight: .bold, design: .monospaced))
                .foregroundStyle(highlighted ? Color.white : (git?.color ?? .secondary))
                .help(git?.label ?? "")
        }
    }

    @ViewBuilder private var sizeText: some View {
        if item.isParent { Text("") }
        else if item.isPackage && dirSize == nil { Text("Paket").foregroundStyle(secondaryColor) }
        else if item.isDir {
            switch dirSize {
            case .some(-1): ProgressView().controlSize(.mini)
            case .some(let s): Text(Fmt.bytes(s)).foregroundStyle(primaryColor)
            case .none: Text("Ordner").foregroundStyle(secondaryColor)
            }
        } else { Text(Fmt.bytes(item.size)).foregroundStyle(primaryColor) }
    }

    private var nameColor: Color {
        if highlighted { return .white }
        if isMarked { return .red }
        return git?.color ?? .primary
    }
    private var primaryColor: Color { highlighted ? .white : .primary }
    private var secondaryColor: Color { highlighted ? .white.opacity(0.85) : .secondary }

    @ViewBuilder private var background: some View {
        if isCursor {
            RoundedRectangle(cornerRadius: 5)
                .fill(isActive ? Color.accentColor : Color.secondary.opacity(0.22))
                .padding(.horizontal, 3)
        } else if isMarked {
            Color.red.opacity(0.08)
        } else if index % 2 == 1 {
            Color.primary.opacity(0.03)
        } else {
            Color.clear
        }
    }
}
