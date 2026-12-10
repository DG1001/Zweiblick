import SwiftUI
import WebKit

/// Syntax-Highlighting über highlight.js (liegt der App bei, BSD-3-Clause)
enum Highlight {
    /// Größere Dateien zeigt weiter Quick Look – sonst stockt die Vorschau
    static let maxBytes = 1_000_000

    /// Ordner mit highlight.js: im App-Bundle unter Resources, bei `swift run`/Tests im SPM-Ressourcenbündel
    static let directory: URL? = {
        let fm = FileManager.default
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r.appendingPathComponent("hljs")) }
        var bases: [URL] = []
        if let exe = Bundle.main.executableURL { bases.append(exe.deletingLastPathComponent()) }
        for b in [Bundle.main] + Bundle.allBundles {
            bases += [b.bundleURL, b.bundleURL.deletingLastPathComponent()]
        }
        for base in bases {
            let bundle = base.appendingPathComponent("Zweiblick_Zweiblick.bundle")
            dirs += [bundle.appendingPathComponent("hljs"), bundle.appendingPathComponent("Contents/Resources/hljs")]
        }
        return dirs.first { fm.fileExists(atPath: $0.appendingPathComponent("highlight.min.js").path) }
    }()

    static var available: Bool { directory != nil }

    /// highlight.js samt Zusatzsprachen als ein Skript
    static let script: String = {
        guard let d = directory else { return "" }
        return ["highlight.min.js", "extra-languages.min.js"]
            .compactMap { try? String(contentsOf: d.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n;\n")
    }()

    /// GitHub-Farben, im dunklen Modus die dunkle Variante
    static let css: String = {
        guard let d = directory else { return "" }
        let light = (try? String(contentsOf: d.appendingPathComponent("github.min.css"), encoding: .utf8)) ?? ""
        let dark = (try? String(contentsOf: d.appendingPathComponent("github-dark.min.css"), encoding: .utf8)) ?? ""
        return light + "\n@media (prefers-color-scheme: dark) {\n" + dark + "\n}\n.hljs { background: transparent !important; }"
    }()

    static let byExtension: [String: String] = {
        var m: [String: String] = [:]
        func add(_ lang: String, _ exts: String...) { for e in exts { m[e] = lang } }
        add("swift", "swift")
        add("python", "py", "pyw", "pyi")
        add("javascript", "js", "mjs", "cjs", "jsx")
        add("typescript", "ts", "tsx", "mts", "cts")
        add("go", "go"); add("rust", "rs")
        add("c", "c", "h")
        add("cpp", "cc", "cpp", "cxx", "c++", "hpp", "hh", "hxx", "h++")
        add("objectivec", "m", "mm")
        add("java", "java"); add("kotlin", "kt", "kts"); add("csharp", "cs")
        add("ruby", "rb", "rake", "gemspec"); add("php", "php"); add("perl", "pl", "pm")
        add("lua", "lua"); add("r", "r")
        add("bash", "sh", "bash", "zsh", "ksh", "command")
        add("sql", "sql")
        add("json", "json", "jsonc", "json5", "geojson", "resolved")
        add("yaml", "yaml", "yml")
        add("ini", "toml", "ini", "cfg", "conf", "editorconfig", "gitconfig")
        add("xml", "xml", "plist", "svg", "xib", "storyboard", "html", "htm", "xhtml", "vue", "csproj", "entitlements")
        add("css", "css"); add("scss", "scss"); add("less", "less")
        add("graphql", "graphql", "gql")
        add("makefile", "mk", "mak")
        add("diff", "diff", "patch")
        add("vbnet", "vb"); add("wasm", "wat", "wast")
        add("markdown", "md", "markdown", "mdown", "mkd", "mkdn")
        add("dockerfile", "dockerfile"); add("cmake", "cmake")
        add("dart", "dart"); add("scala", "scala", "sc")
        add("haskell", "hs"); add("elixir", "ex", "exs"); add("erlang", "erl", "hrl")
        add("clojure", "clj", "cljs", "cljc", "edn"); add("nix", "nix")
        add("powershell", "ps1", "psm1", "psd1"); add("protobuf", "proto")
        add("groovy", "groovy", "gradle"); add("julia", "jl")
        add("latex", "tex", "sty", "cls"); add("ocaml", "ml", "mli")
        add("fsharp", "fs", "fsx", "fsi"); add("elm", "elm"); add("crystal", "cr")
        add("arduino", "ino", "pde"); add("verilog", "v", "sv", "svh", "vh"); add("vhdl", "vhd", "vhdl")
        add("glsl", "glsl", "vert", "frag", "geom", "comp")
        add("x86asm", "asm", "nasm", "s"); add("awk", "awk"); add("tcl", "tcl")
        add("properties", "properties")
        return m
    }()

    static let byName: [String: String] = [
        "makefile": "makefile", "gnumakefile": "makefile",
        "dockerfile": "dockerfile", "containerfile": "dockerfile",
        "cmakelists.txt": "cmake",
        ".bashrc": "bash", ".bash_profile": "bash", ".zshrc": "bash", ".zprofile": "bash", ".zshenv": "bash",
        ".profile": "bash", ".zlogin": "bash",
        ".gitconfig": "ini", ".editorconfig": "ini",
        "gemfile": "ruby", "rakefile": "ruby", "podfile": "ruby", "brewfile": "ruby",
        "jenkinsfile": "groovy", "nginx.conf": "nginx", ".htaccess": "apache",
    ]

    /// Sprache für highlight.js – nil, wenn die Datei kein bekannter Quelltext ist
    static func language(for url: URL) -> String? {
        guard available else { return nil }
        let name = url.lastPathComponent.lowercased()
        if let l = byName[name] { return l }
        return byExtension[url.pathExtension.lowercased()]
    }

    /// Text der Datei – nil bei Binärdaten oder zu großen Dateien
    static func text(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= maxBytes,
              !data.prefix(8000).contains(0) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    /// Nonce für die Skripte der Seite – nichts sonst darf dort laufen
    static func nonce() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "") }

    static func csp(nonce: String, images: Bool = false) -> String {
        let img = images ? " img-src * data: file: blob:;" : ""
        return "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'nonce-\(nonce)'; style-src 'unsafe-inline';\(img)\">"
    }

    /// Ganze Seite: Quelltext mit Zeilennummern
    static func page(code: String, language: String, fontSize: CGFloat) -> String {
        let n = nonce()
        let size = String(format: "%.0f", max(fontSize - 1, 10))
        return """
        <!doctype html><html><head><meta charset="utf-8">\(csp(nonce: n))
        <style>
        :root { color-scheme: light dark; }
        html, body { margin: 0; background: transparent; }
        \(css)
        table.code { border-collapse: collapse; font: \(size)px/1.5 ui-monospace, SFMono-Regular, Menlo, monospace;
                     margin: 6px 0 24px; }
        td.n { color: GrayText; opacity: .65; text-align: right; padding: 0 12px 0 10px; vertical-align: top;
               user-select: none; -webkit-user-select: none; }
        td.n::before { content: attr(data-n); }
        td.c { white-space: pre; padding-right: 16px; }
        </style></head><body>
        <pre id="src" hidden>\(Markdown.escape(code))</pre><table class="code hljs" id="out"></table>
        <script nonce="\(n)">\(script)</script>
        <script nonce="\(n)">
        (function () {
          const src = document.getElementById('src').textContent;
          let html;
          try { html = hljs.highlight(src, { language: '\(language)', ignoreIllegals: true }).value; }
          catch (e) { html = document.getElementById('src').innerHTML; }
          // Zeilen trennen, offene <span> am Zeilenende schließen und in der nächsten Zeile wieder öffnen
          const lines = [], stack = [], re = /(<span[^>]*>)|(<\\/span>)|(\\n)|([^<\\n]+)/g;
          let cur = '', m;
          while ((m = re.exec(html))) {
            if (m[1]) { stack.push(m[1]); cur += m[1]; }
            else if (m[2]) { stack.pop(); cur += m[2]; }
            else if (m[3]) { lines.push(cur + '</span>'.repeat(stack.length)); cur = stack.join(''); }
            else cur += m[4];
          }
          lines.push(cur + '</span>'.repeat(stack.length));
          if (lines.length > 1 && lines[lines.length - 1].replace(/<[^>]*>/g, '') === '') lines.pop();
          document.getElementById('out').innerHTML = lines.map((l, i) =>
            '<tr><td class="n" data-n="' + (i + 1) + '"></td><td class="c">' + (l || ' ') + '</td></tr>').join('');
        })();
        </script>
        </body></html>
        """
    }

    /// Codeblöcke in einer Markdown-Seite einfärben
    static func markdownScript(nonce n: String) -> String {
        guard available else { return "" }
        return """
        <script nonce="\(n)">\(script)</script>
        <script nonce="\(n)">
        document.querySelectorAll('pre code[class^="language-"]').forEach(function (el) {
          const lang = el.className.slice(9);
          if (hljs.getLanguage(lang)) { try { hljs.highlightElement(el); } catch (e) {} }
        });
        </script>
        """
    }
}

/// Quelltext mit Syntax-Highlighting und Zeilennummern. JavaScript läuft nur für die eigene Seite,
/// Netz und fremde Skripte sperrt die Content-Security-Policy.
struct CodeView: NSViewRepresentable {
    let url: URL
    let language: String
    /// Neu laden, wenn sich die Datei ändert
    let stamp: String
    @EnvironmentObject var app: AppModel

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let v = WKWebView(frame: .zero, configuration: config)
        v.navigationDelegate = context.coordinator
        v.setValue(false, forKey: "drawsBackground")
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        let key = "\(stamp)|\(app.fontSize)"
        guard context.coordinator.loaded != key else { return }
        context.coordinator.loaded = key
        let text = Highlight.text(of: url) ?? ""
        v.loadHTMLString(Highlight.page(code: text, language: language, fontSize: app.fontSize), baseURL: nil)
    }
}
