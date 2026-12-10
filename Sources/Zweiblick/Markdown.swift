import SwiftUI
import WebKit

/// Markdown → HTML über den Markdown-Parser von Foundation (inkl. GitHub-Tabellen und Durchstreichen).
/// Der Text wird vollständig maskiert – rohes HTML aus der Datei landet nie ungefiltert in der Seite.
enum Markdown {
    static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]
    static func isMarkdown(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    static func html(_ text: String, baseURL: URL?) -> String {
        let opts = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .full,
                                                           failurePolicy: .returnPartiallyParsedIfPossible)
        guard let doc = try? AttributedString(markdown: text, options: opts, baseURL: baseURL) else {
            return "<pre>\(escape(text))</pre>"
        }
        var out = ""
        var open: [PresentationIntent.IntentType] = []   // geöffnete Blöcke, außen zuerst
        var closers: [String] = []                         // passendes Schluss-Tag je Block
        var columns: [PresentationIntent.TableColumn] = []

        for run in doc.runs {
            let blocks = Array((run.presentationIntent?.components ?? []).reversed())
            var common = 0
            while common < open.count, common < blocks.count, open[common] == blocks[common] { common += 1 }
            out += closers[common...].reversed().joined()
            closers.removeLast(closers.count - common)
            for i in common..<blocks.count {
                let b = blocks[i]
                if case .table(let c) = b.kind { columns = c }
                let inHeader = i > 0 && blocks[i - 1].kind == .tableHeaderRow
                out += openTag(b, inHeader: inHeader, columns: columns)
                closers.append(inHeader ? "</th>" : close(b))
            }
            open = blocks
            out += inline(String(doc[run.range].characters), run: run,
                          inCode: blocks.contains { if case .codeBlock = $0.kind { true } else { false } })
        }
        out += closers.reversed().joined()
        return out
    }

    private static func openTag(_ b: PresentationIntent.IntentType, inHeader: Bool,
                                columns: [PresentationIntent.TableColumn]) -> String {
        switch b.kind {
        case .paragraph: return "<p>"
        case .header(let level): return "<h\(level)>"
        case .orderedList: return "<ol>"
        case .unorderedList: return "<ul>"
        case .listItem: return "<li>"
        case .codeBlock(let lang):
            // „language-…“ – daran erkennt highlight.js die Sprache
            let l = (lang ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            return l.isEmpty ? "<pre><code>" : "<pre><code class=\"language-\(escape(l))\">"
        case .blockQuote: return "<blockquote>"
        case .thematicBreak: return "<hr>"
        case .table: return "<table>"
        case .tableHeaderRow: return "<tr class=\"head\">"
        case .tableRow: return "<tr>"
        case .tableCell(let col):
            var align = ""
            if columns.indices.contains(col) {
                switch columns[col].alignment {
                case .center: align = " style=\"text-align:center\""
                case .right: align = " style=\"text-align:right\""
                default: break
                }
            }
            return inHeader ? "<th\(align)>" : "<td\(align)>"
        @unknown default: return "<div>"
        }
    }

    private static func close(_ b: PresentationIntent.IntentType) -> String {
        switch b.kind {
        case .paragraph: return "</p>\n"
        case .header(let level): return "</h\(level)>\n"
        case .orderedList: return "</ol>\n"
        case .unorderedList: return "</ul>\n"
        case .listItem: return "</li>\n"
        case .codeBlock: return "</code></pre>\n"
        case .blockQuote: return "</blockquote>\n"
        case .thematicBreak: return ""
        case .table: return "</table>\n"
        case .tableHeaderRow, .tableRow: return "</tr>\n"
        case .tableCell: return "</td>"
        @unknown default: return "</div>"
        }
    }

    private static func inline(_ text: String, run: AttributedString.Runs.Run, inCode: Bool) -> String {
        if inCode { return escape(text) }
        let ii = run.inlinePresentationIntent ?? []
        if ii.contains(.lineBreak) { return "<br>" }
        if ii.contains(.softBreak) { return " " }
        var h = escape(text)
        if ii.contains(.code) { h = "<code>\(h)</code>" }
        if ii.contains(.stronglyEmphasized) { h = "<strong>\(h)</strong>" }
        if ii.contains(.emphasized) { h = "<em>\(h)</em>" }
        if ii.contains(.strikethrough) { h = "<del>\(h)</del>" }
        if let img = run.imageURL {
            return "<img src=\"\(escape(img.absoluteString))\" alt=\"\(escape(text))\">"
        }
        if let link = run.link { h = "<a href=\"\(escape(link.absoluteString))\">\(h)</a>" }
        return h
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Vollständige Seite im Stil der Systemschrift, hell und dunkel
    static func page(_ body: String, base: URL) -> String {
        let nonce = Highlight.nonce()
        return """
        <!doctype html><html><head><meta charset="utf-8"><base href="\(escape(base.absoluteString))">
        \(Highlight.csp(nonce: nonce, images: true))
        <style>
        \(Highlight.css)
        :root { color-scheme: light dark; }
        body { font: 13px/1.55 -apple-system, sans-serif; margin: 14px 18px 30px; color: CanvasText; background: transparent; }
        h1, h2 { border-bottom: 1px solid rgba(128,128,128,.28); padding-bottom: .25em; }
        h1 { font-size: 1.75em; } h2 { font-size: 1.4em; } h3 { font-size: 1.15em; }
        h1, h2, h3, h4 { margin: 1.1em 0 .5em; line-height: 1.25; }
        h1:first-child, h2:first-child { margin-top: 0; }
        p, ul, ol, table, pre, blockquote { margin: 0 0 .8em; }
        ul, ol { padding-left: 1.6em; } li > p { margin: 0; }
        code { font: 12px ui-monospace, SFMono-Regular, Menlo, monospace; background: rgba(128,128,128,.15);
               padding: .1em .35em; border-radius: 4px; }
        pre { background: rgba(128,128,128,.11); padding: 10px 12px; border-radius: 8px; overflow-x: auto; }
        pre code, pre code.hljs { background: none; padding: 0; overflow: visible; }
        table { border-collapse: collapse; display: block; overflow-x: auto; }
        th, td { border: 1px solid rgba(128,128,128,.32); padding: 4px 9px; vertical-align: top; }
        tr.head th { background: rgba(128,128,128,.12); text-align: left; }
        blockquote { padding: 0 1em; color: GrayText; border-left: 3px solid rgba(128,128,128,.4); }
        hr { border: 0; border-top: 1px solid rgba(128,128,128,.3); margin: 1.2em 0; }
        a { color: LinkText; text-decoration: none; } a:hover { text-decoration: underline; }
        img { max-width: 100%; }
        </style></head><body>
        \(body)
        \(Highlight.markdownScript(nonce: nonce))
        </body></html>
        """
    }
}

/// Formatierte Markdown-Vorschau. Skripte laufen nur, wenn sie die Nonce der Seite tragen (highlight.js
/// für Codeblöcke) – Inhalte aus der Datei werden ohnehin maskiert. Links öffnen sich im Browser.
struct MarkdownView: NSViewRepresentable {
    let url: URL

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: URL?
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let target = action.request.url {
                NSWorkspace.shared.open(target)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = Highlight.available
        let v = WKWebView(frame: .zero, configuration: config)
        v.navigationDelegate = context.coordinator
        v.setValue(false, forKey: "drawsBackground")
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        guard context.coordinator.loaded != url else { return }
        context.coordinator.loaded = url
        let dir = url.deletingLastPathComponent()
        let text = (try? String(contentsOf: url, encoding: .utf8))
            ?? (try? String(contentsOf: url, encoding: .isoLatin1)) ?? ""
        let html = Markdown.page(Markdown.html(String(text.prefix(2_000_000)), baseURL: dir), base: dir)
        // Als Datei laden, damit relative Bilder aus dem Ordner der Datei erscheinen
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Zweiblick-Vorschau")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let page = tmp.appendingPathComponent("vorschau.html")
        do {
            try html.write(to: page, atomically: true, encoding: .utf8)
            v.loadFileURL(page, allowingReadAccessTo: URL(fileURLWithPath: "/"))
        } catch {
            v.loadHTMLString(html, baseURL: dir)
        }
    }
}
