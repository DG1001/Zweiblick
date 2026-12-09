import SwiftUI
import Quartz

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { ArchiveStore.shared.cleanup() }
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
struct MacCommanderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("MacCommander") {
            ContentView().environmentObject(model)
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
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
            }
            CommandMenu("Gehe zu") {
                Button("Zurück") { model.cur.goBack() }.keyboardShortcut("[", modifiers: .command)
                Button("Vorwärts") { model.cur.goForward() }.keyboardShortcut("]", modifiers: .command)
                Button("Übergeordneter Ordner") { model.cur.goUp() }
                Button("Pfad eingeben …") { model.cur.editingPath = true }.keyboardShortcut("l", modifiers: .command)
                Divider()
                Button("Panels tauschen") { model.swapPanels() }.keyboardShortcut("u", modifiers: .command)
                Button("Versteckte Dateien ein/aus") { model.toggleHidden() }
                Divider()
                Button("Ordner zu Favoriten") { model.addFavorite() }.keyboardShortcut("d", modifiers: .command)
            }
        }
    }
}
