import AppKit

@MainActor
enum Dialogs {
    /// Esc wird nur bei „Cancel“ automatisch belegt, nicht bei „Abbrechen“
    private static func addCancel(_ a: NSAlert) {
        a.addButton(withTitle: "Abbrechen").keyEquivalent = "\u{1b}"
    }

    static func confirm(_ title: String, _ info: String, ok: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.addButton(withTitle: ok)
        addCancel(a)
        return a.runModal() == .alertFirstButtonReturn
    }

    static func prompt(_ title: String, _ info: String = "", initial: String, ok: String = "OK") -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = initial
        a.accessoryView = field
        a.addButton(withTitle: ok)
        addCancel(a)
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = field.stringValue.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    static func error(_ title: String, _ info: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = info
        a.runModal()
    }

    enum Conflict { case replace, skip, keepBoth, cancel }

    static func conflict(_ name: String) -> (Conflict, forAll: Bool) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "„\(name)“ existiert bereits im Zielordner."
        a.informativeText = "Was soll passieren?"
        a.addButton(withTitle: "Ersetzen")
        a.addButton(withTitle: "Überspringen")
        a.addButton(withTitle: "Beide behalten")
        addCancel(a)
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "Für alle weiteren übernehmen"
        let all = { a.suppressionButton?.state == .on }
        switch a.runModal() {
        case .alertFirstButtonReturn: return (.replace, all())
        case .alertSecondButtonReturn: return (.skip, all())
        case .alertThirdButtonReturn: return (.keepBoth, all())
        default: return (.cancel, false)
        }
    }
}
