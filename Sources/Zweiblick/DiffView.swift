import SwiftUI

/// Farbige Darstellung der nicht committeten Änderungen einer Datei
struct DiffView: View {
    let url: URL
    @EnvironmentObject var app: AppModel
    @State private var diff: FileDiff?
    @State private var loaded = false
    /// Neu laden, wenn sich Datei oder Git-Zustand ändern
    let stamp: String

    var body: some View {
        Group {
            if let diff, !diff.isEmpty {
                VStack(spacing: 0) {
                    summary(diff)
                    Divider()
                    if diff.binary && diff.lines.isEmpty {
                        note("Binärdatei geändert – kein Textvergleich möglich", icon: "doc.badge.gearshape")
                    } else {
                        lines(diff)
                    }
                }
            } else if loaded {
                note("Keine Änderungen gegenüber dem letzten Commit", icon: "checkmark.circle")
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: stamp) {
            let u = url
            let d = await Task.detached(priority: .userInitiated) { Git.diff(for: u) }.value
            diff = d
            loaded = true
        }
    }

    private var font: Font { .system(size: max(app.fontSize - 1, 10), design: .monospaced) }

    private func summary(_ d: FileDiff) -> some View {
        HStack(spacing: 10) {
            Text("+\(d.added)").foregroundStyle(.green)
            Text("−\(d.removed)").foregroundStyle(.red)
            Text("gegenüber HEAD").foregroundStyle(.secondary)
            if d.truncated { Text("· gekürzt").foregroundStyle(.orange) }
            Spacer()
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .padding(.horizontal, 10).frame(height: 24)
    }

    private func lines(_ d: FileDiff) -> some View {
        let digits = max(String(d.lines.compactMap { $0.new ?? $0.old }.max() ?? 0).count, 2)
        let gutter = CGFloat(digits) * (max(app.fontSize - 1, 10) * 0.62) + 8
        // lange Zeilen brechen um – für einen schnellen Blick besser als seitlich scrollen
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(d.lines.enumerated()), id: \.offset) { _, l in
                    row(l, gutter: gutter)
                }
            }
            .padding(.vertical, 4)
            .textSelection(.enabled)
        }
        .font(font)
    }

    @ViewBuilder private func row(_ l: DiffLine, gutter: CGFloat) -> some View {
        switch l.kind {
        case .hunk:
            Text(l.text).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.08))
        case .note:
            Text(l.text).italic().foregroundStyle(.secondary).padding(.horizontal, 8)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(l.old.map(String.init) ?? "").frame(width: gutter, alignment: .trailing).foregroundStyle(.tertiary)
                Text(l.new.map(String.init) ?? "").frame(width: gutter, alignment: .trailing).foregroundStyle(.tertiary)
                Text(l.kind == .add ? " + " : l.kind == .del ? " − " : "   ").foregroundStyle(mark(l.kind))
                Text(l.text.isEmpty ? " " : l.text)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
            }
            .background(background(l.kind))
        }
    }

    private func mark(_ k: DiffLine.Kind) -> Color {
        k == .add ? .green : k == .del ? .red : .secondary
    }

    private func background(_ k: DiffLine.Kind) -> Color {
        switch k {
        case .add: Color.green.opacity(0.14)
        case .del: Color.red.opacity(0.14)
        default: .clear
        }
    }

    private func note(_ text: String, icon: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 30)).foregroundStyle(.tertiary)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
