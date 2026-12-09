import Foundation
import AppKit
import UniformTypeIdentifiers

struct FileItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let isDir: Bool
    let isPackage: Bool
    let size: Int64
    let modified: Date?
    let isParent: Bool

    var id: URL { isParent ? url.appendingPathComponent("..") : url }
    var ext: String { url.pathExtension.lowercased() }
    /// Ordner, in die man per Enter hineinwechselt (Pakete wie .app werden geöffnet)
    var isEnterable: Bool { isParent || (isDir && !isPackage) }
}

enum SortKey: String { case name, ext, size, date }

enum Fmt {
    static let date: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "dd.MM.yy HH:mm"; return f
    }()
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]
    static func icon(for item: FileItem) -> NSImage {
        if item.isParent || (item.isDir && !item.isPackage) {
            return cached("folder") { NSWorkspace.shared.icon(for: .folder) }
        }
        if item.isPackage {
            return cached(item.url.path) { NSWorkspace.shared.icon(forFile: item.url.path) }
        }
        let ext = item.ext
        return cached("ext:" + ext) {
            NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }
    }
    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let i = cache[key] { return i }
        let i = make(); cache[key] = i; return i
    }
}
