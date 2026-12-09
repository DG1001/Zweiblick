import AppKit
import Quartz

/// Native Übersicht (Quick Look) – folgt dem Cursor, solange sie offen ist
@MainActor
final class QuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLook()
    private var url: URL?
    /// Tasten, die im Übersichtsfenster landen, gehen an die Liste (Pfeile bewegen den Cursor)
    var keyHandler: ((NSEvent) -> Bool)?

    var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    func toggle(_ u: URL) {
        if isVisible { close(); return }
        url = u
        guard let panel = QLPreviewPanel.shared() else { return }
        // wie im Finder: Fenster bleibt aktiv, die Übersicht schwebt daneben – so steuern die Pfeiltasten die Liste
        let key = NSApp.keyWindow
        panel.updateController()
        panel.orderFront(nil)
        panel.reloadData()
        // Die Übersicht holt sich den Fokus verzögert – danach zurück ans Hauptfenster
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { key?.makeKey() }
        }
    }

    func follow(_ u: URL?) {
        guard isVisible, let u, u != url else { return }
        url = u
        QLPreviewPanel.shared().reloadData()
    }

    func close() { if isVisible { QLPreviewPanel.shared().orderOut(nil) } }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated {
            guard event.type == .keyDown, let keyHandler else { return false }
            return keyHandler(event)
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { url == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { url.map { $0 as NSURL } }
    }
}
