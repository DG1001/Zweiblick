import SwiftUI
import AppKit
import Darwin
import SwiftTerm

/// Eingebettetes Terminal (SwiftTerm) – läuft weiter, auch wenn es ausgeblendet ist.
@MainActor
final class TerminalSession: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    let view: LocalProcessTerminalView
    @Published private(set) var title = "Terminal"
    @Published private(set) var running = false
    @Published private(set) var exitInfo: String?

    override init() {
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        super.init()
        view.processDelegate = self
        view.optionAsMetaKey = false          // ⌥ bleibt für @, [, ], { … auf deutschen Tastaturen
        view.caretColor = .controlAccentColor
        applyStyle(fontSize: 12)
    }

    func applyStyle(fontSize: CGFloat) {
        view.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        // Systemfarben im aktuellen Erscheinungsbild auflösen – das Terminal übernimmt sie als feste Farben
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.nativeBackgroundColor = NSColor.textBackgroundColor.usingColorSpace(.deviceRGB) ?? .textBackgroundColor
            view.nativeForegroundColor = NSColor.textColor.usingColorSpace(.deviceRGB) ?? .textColor
        }
    }

    var isStarted: Bool { running || exitInfo != nil }

    /// Hat das Terminal gerade die Tastatur?
    var hasFocus: Bool {
        guard let r = view.window?.firstResponder as? NSView else { return false }
        return r === view || r.isDescendant(of: view)
    }

    /// Startet die Login-Shell im Ordner des Panels – oder eine ssh-Sitzung, wenn das Panel einen Server zeigt
    func start(in pane: Pane) {
        exitInfo = nil
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Zweiblick"
        if env["LANG"] == nil { env["LANG"] = "de_DE.UTF-8" }
        let environment = env.map { "\($0.key)=\($0.value)" }
        if let r = pane.remote {
            view.startProcess(executable: "/bin/sh", args: ["-c", "exec " + r.sshCommand(cd: pane.url.path)],
                              environment: environment, execName: "sh",
                              currentDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
            title = r.host.title
        } else {
            let shell = env["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
            // „-zsh“ als Programmname macht daraus eine Login-Shell (lädt .zprofile, PATH von Homebrew …)
            view.startProcess(executable: shell, args: [], environment: environment,
                              execName: "-" + (shell as NSString).lastPathComponent,
                              currentDirectory: pane.url.resolvingSymlinksInPath().path)
            title = (shell as NSString).lastPathComponent
        }
        running = true
    }

    func restart(in pane: Pane) {
        if running { view.terminate() }
        view.feed(text: "\u{1b}c")          // Bildschirm zurücksetzen (RIS)
        start(in: pane)
    }

    /// Läuft gerade nur die Shell (kein htop, kein Editor …)? Dann darf man ihr ein `cd` schicken.
    var shellIsIdle: Bool {
        guard running, let p = view.process else { return false }
        let fg = tcgetpgrp(p.childfd)
        return fg > 0 && fg == p.shellPid
    }

    /// Aktueller Ordner der Shell (über den Prozess, funktioniert mit jeder Shell)
    var shellDirectory: URL? {
        guard running, let p = view.process, p.shellPid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(p.shellPid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    /// Schickt `cd` an die Shell (nur, wenn sie gerade am Prompt wartet)
    @discardableResult
    func cd(_ dir: URL) -> Bool {
        guard shellIsIdle else { return false }
        let escaped = "'" + dir.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        // ⌃U leert eine angefangene Eingabe, das Leerzeichen hält den Befehl aus dem Verlauf
        let text = "\u{15} cd -- \(escaped)\r"
        view.send(data: ArraySlice(Array(text.utf8)))
        return true
    }

    func focus() { view.window?.makeFirstResponder(view) }
    /// Tastatur zurück an die Panels – über das eigene Fenster, nicht NSApp.keyWindow (das ist nicht immer unseres)
    func unfocus() { if hasFocus { view.window?.makeFirstResponder(nil) } }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        if !title.isEmpty { self.title = title }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        running = false
        exitInfo = exitCode.map { "Beendet (Status \($0))" } ?? "Beendet"
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        running = false
        exitInfo = "Start fehlgeschlagen: \(error)"
    }
}

/// Panel mit Kopfzeile und dem Terminal darunter
struct TerminalPane: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var session: TerminalSession

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "terminal").foregroundStyle(.tint)
                Text(session.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                if let info = session.exitInfo {
                    Text(info).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if session.exitInfo != nil {
                    Button { session.restart(in: app.cur); session.focus() } label: {
                        Label("Neu starten", systemImage: "arrow.clockwise")
                    }.help("Neue Shell im Ordner des aktiven Panels")
                } else if !app.cur.isRemote {
                    Button { app.terminalFollowPanel() } label: { Label("cd", systemImage: "arrow.down.right") }
                        .help("Terminal in den Ordner des aktiven Panels wechseln")
                    Button { app.panelFollowTerminal() } label: { Label("Panel", systemImage: "arrow.up.left") }
                        .help("Aktives Panel auf den Ordner des Terminals setzen")
                }
                Button { app.terminalWide.toggle(); DispatchQueue.main.async { session.focus() } } label: {
                    Image(systemName: app.terminalWide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }
                .help(app.terminalWide ? "Wieder neben den Panels zeigen" : "Über die ganze Fensterbreite")
                Button { app.side = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Ausblenden – Programme im Terminal laufen weiter (⌥⌘J)")
            }
            .buttonStyle(.borderless).labelStyle(.titleAndIcon).font(.system(size: 11))
            .padding(.horizontal, 10).frame(height: 30)
            Divider()
            TerminalHost(session: session)
                .padding(.leading, 4)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if !session.isStarted { session.start(in: app.cur) }
            DispatchQueue.main.async { session.focus() }
        }
    }
}

/// Hängt die dauerhafte Terminal-Ansicht in die SwiftUI-Hierarchie (auch beim Seitenwechsel)
struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if session.view.superview !== container { attach(to: container) }
    }

    private func attach(to container: NSView) {
        session.view.removeFromSuperview()
        session.view.frame = container.bounds
        session.view.autoresizingMask = [.width, .height]
        container.addSubview(session.view)
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {}
}
