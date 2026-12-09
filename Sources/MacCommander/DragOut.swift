import AppKit

/// Ziehen aus der Liste mit AppKit statt SwiftUI: SwiftUI legt beim Ziehen eine Kopie im Cache an,
/// sodass Finder & Co. nicht die Originaldatei bekommen (und nie verschieben). AppKit übergibt den echten Pfad.
@MainActor
final class DragOut: NSObject, NSDraggingSource {
    static let shared = DragOut()

    /// Zeile unter dem Mauszeiger (von den Zeilen per onHover gesetzt, ohne Neuzeichnen)
    var hovered: (pane: Pane, index: Int)?
    private var start: (point: NSPoint, pane: Pane, index: Int)?
    private var monitor: Any?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) ?? false } ? nil : e
        }
    }

    private func handle(_ e: NSEvent) -> Bool {
        switch e.type {
        case .leftMouseDown:
            start = hovered.map { (e.locationInWindow, $0.pane, $0.index) }
            return false
        case .leftMouseDragged:
            guard let s = start, let view = e.window?.contentView else { return false }
            let d = hypot(e.locationInWindow.x - s.point.x, e.locationInWindow.y - s.point.y)
            guard d > 4 else { return false }
            start = nil
            return begin(from: s.pane, index: s.index, event: e, in: view)
        default:
            start = nil
            return false
        }
    }

    private func begin(from pane: Pane, index: Int, event: NSEvent, in view: NSView) -> Bool {
        guard pane.items.indices.contains(index) else { return false }
        let item = pane.items[index]
        guard !item.isParent, item.url.isFileURL else { return false }   // Serverdateien: F5 lädt herunter
        // Gehört die Zeile zur Markierung, wird die ganze Markierung gezogen
        let urls = pane.marked.contains(item.url) ? pane.items.filter { pane.marked.contains($0.url) }.map(\.url) : [item.url]
        let p = view.convert(event.locationInWindow, from: nil)
        let items = urls.enumerated().map { i, u -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: u as NSURL)
            let off = CGFloat(min(i, 4)) * 4
            d.setDraggingFrame(NSRect(x: p.x - 16 + off, y: p.y - 16 - off, width: 32, height: 32),
                               contents: NSWorkspace.shared.icon(forFile: u.path))
            return d
        }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .pile
        return true
    }

    nonisolated func draggingSession(_ session: NSDraggingSession,
                                     sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Kopieren oder Verschieben entscheidet das Ziel (Finder: gleiches Laufwerk = verschieben)
        context == .outsideApplication ? [.copy, .move, .link, .generic] : [.copy, .move, .generic]
    }
}
