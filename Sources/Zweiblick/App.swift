import SwiftUI
import Quartz

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            ArchiveStore.shared.cleanup()
            SFTPRegistry.shared.connections.forEach { $0.disconnect() }   // ssh-Master beenden
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // Quick Look sucht seinen Steuerer in der Responder-Kette – der App-Delegate gehört dazu
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = QuickLook.shared; panel.delegate = QuickLook.shared }
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }
}

@main
struct ZweiblickApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Zweiblick") {
            ContentView().environmentObject(model)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button(model.undoTitle.map { "„\($0)“ widerrufen" } ?? "Widerrufen") { model.undoOrText() }
                    .keyboardShortcut("z", modifiers: .command)
                Button("Wiederholen") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(before: .toolbar) {
                Button(model.quickView ? "Vorschau schließen" : "Vorschau im anderen Panel") { model.toggleQuickView() }
                    .keyboardShortcut("q", modifiers: .control)
                Button(model.previewBelow ? "Vorschau unter der Liste ausblenden" : "Vorschau unter der Liste") {
                    model.togglePreviewBelow()
                }.keyboardShortcut("q", modifiers: [.control, .shift])
                Divider()
                Button(model.side == .terminal ? "Zwischen Terminal und Panels wechseln" : "Terminal im anderen Panel") {
                    model.toggleTerminal()
                }.keyboardShortcut("j", modifiers: [.command, .option])
                Button(model.terminalWide ? "Terminal neben den Panels" : "Terminal über volle Breite") {
                    if model.side != .terminal { model.toggleTerminal() }
                    model.terminalWide.toggle()
                }.keyboardShortcut("j", modifiers: [.command, .option, .shift])
                Button("Terminal ausblenden") { model.hideTerminal() }
                Menu("Erscheinungsbild") {
                    ForEach(AppModel.Theme.allCases) { t in
                        Button((model.theme == t ? "✓ " : "    ") + t.title) { model.theme = t }
                    }
                }
                Menu("Spalten") {
                    ForEach(Column.allCases) { c in
                        Button((model.columns.contains(c) ? "✓ " : "    ") + c.title) { model.toggleColumn(c) }
                    }
                    Divider()
                    Button("Standardspalten") { model.resetColumns() }
                }
                Button("Schrift größer") { model.changeFont(1) }.keyboardShortcut("+", modifiers: [.command, .option])
                Button("Schrift kleiner") { model.changeFont(-1) }.keyboardShortcut("-", modifiers: [.command, .option])
                Button("Normale Schriftgröße") { model.changeFont(0) }.keyboardShortcut("0", modifiers: [.command, .option])
                Divider()
                Button("Versteckte Dateien ein/aus") { model.toggleHidden() }
                Divider()
            }
            CommandMenu("Tags") {
                ForEach(Array(Tags.menuOrder.enumerated()), id: \.offset) { n, idx in
                    Button(Tags.names[idx]) { model.toggleTag(idx) }
                        .keyboardShortcut(KeyEquivalent(Character(String(n + 1))), modifiers: .control)
                }
                Divider()
                Button("Alle Tags entfernen") { model.clearTags() }.keyboardShortcut("0", modifiers: .control)
            }
            CommandGroup(replacing: .newItem) {
                Button("Neuer Tab") { model.cur.newTab() }.keyboardShortcut("t", modifiers: .command)
                Button("Tab schließen") { model.cur.closeTab(model.cur.tabIndex) }
                Divider()
                Button("Neue Datei … (⇧F4)") { model.newFile() }
                Button("Neuer Ordner … (F7)") { model.makeFolder() }
            }
            CommandMenu("Befehle") {
                Button("Umbenennen") { model.rename() }.keyboardShortcut("2", modifiers: .command)
                Button("Ansehen") { model.view() }.keyboardShortcut("3", modifiers: .command)
                Button("Bearbeiten") { model.edit() }.keyboardShortcut("4", modifiers: .command)
                Button("Kopieren") { model.transfer(move: false) }.keyboardShortcut("5", modifiers: .command)
                Button("Verschieben") { model.transfer(move: true) }.keyboardShortcut("6", modifiers: .command)
                Button("Neuer Ordner") { model.makeFolder() }.keyboardShortcut("7", modifiers: .command)
                Button("In den Papierkorb") { model.trash() }.keyboardShortcut("8", modifiers: .command)
                Divider()
                Button("Als ZIP packen … (⌥F5)") { model.pack() }
                Button("Suchen … (⌥F7)") { model.openSearch() }.keyboardShortcut("f", modifiers: .command)
                Button("Mehrfach umbenennen …") { model.openRename() }.keyboardShortcut("m", modifiers: .control)
                Button("Ordner vergleichen … (⇧F2)") { model.openCompare() }
                Button("Prüfsummen …") { model.openChecksum() }
                Divider()
                Button("Pfad kopieren") { model.copyPaths() }.keyboardShortcut("c", modifiers: [.command, .option])
                Button("Im Finder zeigen") { model.revealInFinder() }.keyboardShortcut("r", modifiers: [.command, .option])
                Button("Terminal hier öffnen") { model.openTerminal() }.keyboardShortcut("t", modifiers: [.command, .option])
                Divider()
                Button("Befehlszeile") { model.focusCommand = true }.keyboardShortcut("j", modifiers: .command)
            }
            CommandMenu("Markieren") {
                Button("Alles markieren") { model.cur.markAll() }
                Button("Nichts markieren") { model.cur.marked = [] }.keyboardShortcut("a", modifiers: [.command, .option])
                Button("Markierung umkehren") { model.cur.invertMarks() }.keyboardShortcut("i", modifiers: [.command, .shift])
                Divider()
                Button("Gruppe markieren …") { model.selectPattern(select: true) }.keyboardShortcut("+", modifiers: .command)
                Button("Gruppe abwählen …") { model.selectPattern(select: false) }.keyboardShortcut("-", modifiers: .command)
                Divider()
                Button("Schnellfilter (⌃S)") { model.cur.filter = model.cur.filter == nil ? "" : nil }
            }
            CommandMenu("Gehe zu") {
                Button("Zurück") { model.cur.goBack() }.keyboardShortcut("[", modifiers: .command)
                Button("Vorwärts") { model.cur.goForward() }.keyboardShortcut("]", modifiers: .command)
                Button("Übergeordneter Ordner") { model.cur.goUp() }
                Button("Pfad eingeben …") { model.cur.editingPath = true }.keyboardShortcut("l", modifiers: .command)
                Divider()
                Button("Panels tauschen") { model.swapPanels() }.keyboardShortcut("u", modifiers: .command)
                Divider()
                Button("Mit Server verbinden …") { model.openConnect() }.keyboardShortcut("k", modifiers: .command)
                Button("Server trennen") { model.disconnect(model.cur) }
                Divider()
                Button("Ordner zu Favoriten") { model.addFavorite() }.keyboardShortcut("d", modifiers: .command)
            }
        }
    }
}
