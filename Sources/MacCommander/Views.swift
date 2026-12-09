import SwiftUI
import UniformTypeIdentifiers

// MARK: - Fenster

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

    private var commandLine: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .heavy)).foregroundStyle(.tint)
            Text("\(app.cur.title) $").lineLimit(1).font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary).fixedSize()
            TextField("Befehl ausführen …  (cd, ls, git …)  ⌘J", text: $app.command)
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
            Button { app.toggleHidden() } label: {
                Label("Versteckte Dateien", systemImage: app.cur.showHidden ? "eye" : "eye.slash")
            }.help("Versteckte Dateien ein/aus (⌘⇧.)")
            Button { app.swapPanels() } label: { Label("Panels tauschen", systemImage: "arrow.left.arrow.right") }
                .help("Panels tauschen (⌘U)")
            Button { app.openCompare() } label: { Label("Vergleichen", systemImage: "rectangle.split.2x1") }
                .help("Ordner vergleichen (⇧F2)")
            Button { app.openTerminal() } label: { Label("Terminal", systemImage: "terminal") }
                .help("Terminal hier öffnen (⌥⌘T)")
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
        switch (n, shift, opt) {
        case (2, true, _): return ("Vergleichen", app.openCompare)
        case (4, true, _): return ("Neue Datei", app.newFile)
        case (5, _, true): return ("Packen", app.pack)
        case (7, _, true): return ("Suchen", app.openSearch)
        case (_, true, _), (_, _, true): return nil
        case (2, _, _): return ("Umbenennen", app.rename)
        case (3, _, _): return ("Ansehen", app.view)
        case (4, _, _): return ("Bearbeiten", app.edit)
        case (5, _, _): return ("Kopieren", { app.transfer(move: false) })
        case (6, _, _): return ("Verschieben", { app.transfer(move: true) })
        case (7, _, _): return ("Ordner", app.makeFolder)
        case (8, _, _): return ("Löschen", app.trash)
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

    var body: some View {
        VStack(spacing: 0) {
            PlacesBar(pane: pane)
            if pane.tabs.count > 1 { tabBar }
            PathBar(pane: pane, isActive: isActive)
            header
            Divider()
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

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(pane.items.enumerated()), id: \.element.id) { i, item in
                        RowView(item: item, index: i, isCursor: i == pane.cursor,
                                isMarked: pane.marked.contains(item.url), isActive: isActive,
                                dirSize: pane.dirSizes[item.url])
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
        NSApp.keyWindow?.makeFirstResponder(nil)   // Tastatur zurück an die Liste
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
        if !item.isParent {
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
            Divider()
            Button("Ins andere Panel kopieren") { prepare(i, item); app.transfer(move: false) }
            Button("Ins andere Panel verschieben") { prepare(i, item); app.transfer(move: true) }
            Button("Umbenennen …") { prepare(i, item); app.rename() }
            Button("Als ZIP packen …") { prepare(i, item); app.pack() }
            Divider()
            Button("In den Papierkorb", role: .destructive) { prepare(i, item); app.trash() }
        } else {
            Button("Übergeordneter Ordner") { pane.goUp() }
        }
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(pane.tabs.enumerated()), id: \.offset) { i, t in
                    let sel = i == pane.tabIndex
                    HStack(spacing: 5) {
                        Image(systemName: "folder.fill").font(.system(size: 10))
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
            col("Name", .name).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 22)
            col("Typ", .ext).frame(width: 44, alignment: .leading)
            col("Größe", .size).frame(width: 78, alignment: .trailing)
            col("Geändert", .date).frame(width: 104, alignment: .trailing)
        }
        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 8).frame(height: 22)
    }

    private func col(_ t: String, _ k: SortKey) -> some View {
        Button { pane.sort(by: k) } label: {
            HStack(spacing: 3) {
                Text(t).foregroundStyle(pane.sortKey == k ? Color.primary : Color.secondary)
                if pane.sortKey == k {
                    Image(systemName: pane.ascending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                }
            }
        }.buttonStyle(.plain).help("Nach \(t) sortieren")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(pane.footer).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(pane.error == nil ? Color.secondary : Color.orange)
            Spacer(minLength: 4)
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

// MARK: - Orte & Favoriten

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
                    ForEach(app.volumes, id: \.url) { v in
                        PlaceButton(title: v.name, icon: v.url.path == "/" ? "internaldrive" : "externaldrive",
                                    showTitle: true, selected: pane.url.path.hasPrefix(v.url.path) && (v.url.path != "/" || !pane.url.path.hasPrefix("/Volumes/"))) {
                            go(v.url)
                        }
                    }
                    Divider().frame(height: 14).padding(.horizontal, 4)
                    ForEach(Self.places, id: \.2) { p in
                        PlaceButton(title: p.0, icon: p.1, showTitle: false, selected: pane.url == p.2) { go(p.2) }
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
                Image(systemName: "folder").foregroundStyle(.secondary)
                TextField("Pfad", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if text != pane.displayPath { app.go(pane, to: text) }
                        finish()
                    }
                    .onExitCommand { finish() }
                    .onAppear { text = pane.displayPath; focused = true }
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

    private func finish() {
        pane.editingPath = false
        NSApp.keyWindow?.makeFirstResponder(nil)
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

struct RowView: View {
    let item: FileItem
    let index: Int
    let isCursor: Bool
    let isMarked: Bool
    let isActive: Bool
    let dirSize: Int64?

    private var highlighted: Bool { isCursor && isActive }

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: IconCache.icon(for: item)).resizable().frame(width: 16, height: 16)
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
                if isMarked {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 10))
                        .foregroundStyle(highlighted ? Color.white : Color.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.isDir ? "" : item.ext).lineLimit(1)
                .frame(width: 44, alignment: .leading).foregroundStyle(secondaryColor)
            sizeText.frame(width: 78, alignment: .trailing)
            Text(item.modified.map { Fmt.date.string(from: $0) } ?? "")
                .frame(width: 104, alignment: .trailing).foregroundStyle(secondaryColor)
        }
        .font(.system(size: 12)).monospacedDigit()
        .fontWeight(isMarked ? .semibold : .regular)
        .padding(.horizontal, 8).frame(height: 22)
        .background(background)
    }

    @ViewBuilder private var sizeText: some View {
        if item.isParent { Text("") }
        else if item.isDir && !item.isPackage {
            switch dirSize {
            case .some(-1): ProgressView().controlSize(.mini)
            case .some(let s): Text(Fmt.bytes(s)).foregroundStyle(primaryColor)
            case .none: Text("Ordner").foregroundStyle(secondaryColor)
            }
        } else { Text(Fmt.bytes(item.size)).foregroundStyle(primaryColor) }
    }

    private var nameColor: Color { highlighted ? .white : (isMarked ? .red : .primary) }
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
