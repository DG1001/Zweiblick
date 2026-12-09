import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { ArchiveStore.shared.cleanup() }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct MacCommanderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("MacCommander") {
            ContentView().environmentObject(model)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Befehle") {
                Button("Umbenennen") { model.rename() }.keyboardShortcut("2", modifiers: .command)
                Button("Ansehen") { model.view() }.keyboardShortcut("3", modifiers: .command)
                Button("Bearbeiten") { model.edit() }.keyboardShortcut("4", modifiers: .command)
                Button("Kopieren") { model.transfer(move: false) }.keyboardShortcut("5", modifiers: .command)
                Button("Verschieben") { model.transfer(move: true) }.keyboardShortcut("6", modifiers: .command)
                Button("Neuer Ordner") { model.makeFolder() }.keyboardShortcut("7", modifiers: .command)
                Button("In den Papierkorb") { model.trash() }.keyboardShortcut("8", modifiers: .command)
                Divider()
                Button("Suchen … (⌥F7)") { model.openSearch() }.keyboardShortcut("f", modifiers: .command)
                Button("Mehrfach umbenennen …") { model.openRename() }.keyboardShortcut("m", modifiers: .control)
                Button("Ordner vergleichen … (⇧F2)") { model.openCompare() }
                Divider()
                Button("Neuer Tab") { model.cur.newTab() }.keyboardShortcut("t", modifiers: .command)
                Button("Tab schließen") { model.cur.closeTab(model.cur.tabIndex) }
                Divider()
                Button("Befehlszeile fokussieren") { model.focusCommand = true }.keyboardShortcut("j", modifiers: .command)
            }
        }
    }
}
