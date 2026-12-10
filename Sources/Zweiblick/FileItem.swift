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
    var isSymlink = false
    var isHidden = false
    var created: Date? = nil
    /// POSIX-Rechte (0 = unbekannt)
    var mode: UInt16 = 0
    var tags: [String] = []

    /// „drwxr-xr-x“
    var permissions: String {
        guard mode != 0 else { return "" }
        let letters = Array("rwxrwxrwx")
        var s = isSymlink ? "l" : (isDir ? "d" : "-")
        for i in 0..<9 { s.append(mode & (1 << (8 - i)) != 0 ? letters[i] : "-") }
        return s
    }

    var id: URL { isParent ? url.appendingPathComponent("..") : url }
    var ext: String { url.pathExtension.lowercased() }
    /// Ordner, in die man per Enter hineinwechselt (Pakete wie .app werden geöffnet)
    var isEnterable: Bool { isParent || (isDir && !isPackage) }
}

enum SortKey: String { case name, ext, size, date, created }

/// Spalten rechts vom Namen – Breite und Auswahl sind einstellbar
enum Column: String, CaseIterable, Identifiable, Codable {
    case ext, size, date, created, perms, git
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ext: "Typ"
        case .size: "Größe"
        case .date: "Geändert"
        case .created: "Erstellt"
        case .perms: "Rechte"
        case .git: "Git"
        }
    }
    var defaultWidth: CGFloat {
        switch self {
        case .ext: 44
        case .size: 78
        case .date, .created: 104
        case .perms: 82
        case .git: 30
        }
    }
    var sortKey: SortKey? {
        switch self {
        case .ext: .ext
        case .size: .size
        case .date: .date
        case .created: .created
        case .perms, .git: nil
        }
    }
    var trailing: Bool { self == .size || self == .date || self == .created }
    static let defaults: [Column] = [.ext, .size, .date, .git]
}

/// Finder-Tags: Farben der Standard-Tags
@MainActor
enum Tags {
    /// Reihenfolge wie im Finder-Menü: Rot, Orange, Gelb, Grün, Blau, Lila, Grau (Indizes in fileLabels)
    static let menuOrder = [6, 7, 5, 2, 4, 3, 1]
    static var names: [String] { NSWorkspace.shared.fileLabels }
    static func color(for tag: String) -> NSColor? {
        guard let i = names.firstIndex(of: tag), i > 0, i < NSWorkspace.shared.fileLabelColors.count else { return nil }
        return NSWorkspace.shared.fileLabelColors[i]
    }
    static func set(_ tags: [String], on url: URL) throws {
        try (url as NSURL).setResourceValue(tags as NSArray, forKey: .tagNamesKey)
    }
}

enum Fmt {
    static let date: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "dd.MM.yy HH:mm"; return f
    }()
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter(); f.countStyle = .file; f.allowsNonnumericFormatting = false; return f
    }()
    static func bytes(_ n: Int64) -> String { byteFormatter.string(fromByteCount: n) }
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

/// Programme zum Öffnen, je Dateiendung zwischengespeichert
@MainActor
enum AppsCache {
    private static var cache: [String: [URL]] = [:]
    static func apps(for url: URL) -> [URL] {
        let key = url.pathExtension.lowercased()
        if let a = cache[key] { return a }
        let a = Array(NSWorkspace.shared.urlsForApplications(toOpen: url).prefix(12))
        cache[key] = a
        return a
    }
}
