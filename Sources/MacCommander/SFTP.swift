import Foundation

/// Ein SSH-Ziel. Anmeldung, Schlüssel und Hostprüfung laufen über das System-ssh –
/// also mit ~/.ssh/config, ssh-agent und known_hosts. Passwörter fragt ein Dialog ab (nie gespeichert).
struct RemoteHost: Codable, Hashable, Identifiable {
    var destination: String          // Alias aus ~/.ssh/config oder benutzer@server
    var port: Int? = nil
    var identity: String? = nil      // Schlüsseldatei
    var path: String? = nil          // Startordner
    var options: String? = nil       // weitere ssh-Optionen, z. B. „-o ProxyJump=…“
    var id: String { title + (path ?? "") }
    var title: String { destination + (port.map { ":\($0)" } ?? "") }

    /// Einträge aus ~/.ssh/config ohne Platzhalter
    static func configHosts() -> [String] {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        var hosts: [String] = []
        for line in text.split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" })
            guard parts.count > 1, parts[0].lowercased() == "host" else { continue }
            hosts += parts.dropFirst().map(String.init).filter { !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!") }
        }
        return hosts
    }
}

struct RemoteEntry: Sendable {
    let name: String
    let isDir: Bool
    let isLink: Bool
    let size: Int64
    let modified: Date?
    let mode: UInt16
}

struct SFTPError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Aktive Verbindungen, damit der Verlauf auch nach einem Panelwechsel zurück auf den Server führt
@MainActor
final class SFTPRegistry {
    static let shared = SFTPRegistry()
    private(set) var connections: [SFTPConnection] = []
    func add(_ c: SFTPConnection) { connections.append(c) }
    func remove(_ c: SFTPConnection) { connections.removeAll { $0 === c } }
    func connection(for url: URL) -> SFTPConnection? { connections.first { $0.owns(url) } }
}

/// Eine Verbindung = ein ssh-Master (ControlMaster). Jeder Befehl startet ein kurzes `sftp -b`,
/// das die bestehende Verbindung mitbenutzt – schnell, ohne erneute Anmeldung.
final class SFTPConnection: @unchecked Sendable {
    let host: RemoteHost
    let key = UUID().uuidString.lowercased()
    private(set) var home = "/"
    /// Unix-Sockets dürfen höchstens 104 Zeichen lang sein (ssh hängt beim Anlegen noch etwas an),
    /// der temporäre Ordner von macOS ist dafür zu lang – daher kurz unter /tmp, je Benutzer und Verbindung
    private lazy var controlPath = "/tmp/mc-\(getuid())-\(key.prefix(10))"

    private init(host: RemoteHost) { self.host = host }

    static func connect(_ host: RemoteHost) async throws -> SFTPConnection {
        let c = SFTPConnection(host: host)
        try await Task.detached {
            try c.ensureMaster()
            c.home = try c.pwd(nil)
        }.value
        return c
    }

    // MARK: URLs – intern sftp://<schlüssel>/<pfad>, damit kein lokaler Code sie mit Dateien verwechselt

    func url(_ path: String) -> URL {
        var c = URLComponents()
        c.scheme = "sftp"
        c.host = key
        c.path = path.isEmpty ? "/" : path
        return c.url!
    }

    func owns(_ url: URL) -> Bool { url.scheme == "sftp" && url.host?.lowercased() == key }

    static func join(_ dir: String, _ name: String) -> String { dir == "/" ? "/" + name : dir + "/" + name }

    // MARK: Befehle

    private var sshOptions: [String] {
        var o = ["-o", "ControlMaster=auto", "-o", "ControlPath=\(controlPath)", "-o", "ControlPersist=600",
                 "-o", "ServerAliveInterval=30", "-o", "ConnectTimeout=15"]
        if let i = host.identity, !i.isEmpty { o += ["-i", (i as NSString).expandingTildeInPath] }
        if let extra = host.options, !extra.isEmpty { o += extra.split(separator: " ").map(String.init) }
        return o
    }

    private func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"   // UTF-8 für Umlaute, englische Monatsnamen für „ls -l“
        env["SSH_ASKPASS"] = Askpass.path
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["DISPLAY"] = ":0"
        return env
    }

    /// Startet bei Bedarf den ssh-Master; fragt dabei ggf. per Dialog nach Passwort oder Hostschlüssel
    private func ensureMaster() throws {
        let port = host.port.map { ["-p", String($0)] } ?? []
        let check = run("/usr/bin/ssh", sshOptions + port + ["-O", "check", host.destination])
        if check.status == 0 { return }
        // stderr in eine Datei: der Master läuft im Hintergrund weiter und hielte eine Pipe offen
        let log = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mc-ssh-\(key).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: log) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = sshOptions + port + ["-f", "-N", host.destination]
        p.environment = environment()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = try FileHandle(forWritingTo: log)
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw SFTPError(message: Self.clean(text, fallback: "Verbindung zu \(host.title) fehlgeschlagen"))
        }
    }

    private func run(_ tool: String, _ args: [String], input: String? = nil) -> (status: Int32, out: Data, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = environment()
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = input == nil ? FileHandle.nullDevice : inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        do { try p.run() } catch { return (-1, Data(), error.localizedDescription) }
        if let input {
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            try? inPipe.fileHandleForWriting.close()
        }
        // stderr parallel lesen, sonst kann ein voller Puffer alles blockieren
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { errData = errPipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return (p.terminationStatus, out, String(decoding: errData, as: UTF8.self))
    }

    /// Führt sftp-Befehle im Stapelmodus aus; der erste Fehler bricht ab
    @discardableResult
    func sftp(_ commands: [String]) throws -> String {
        try ensureMaster()
        let port = host.port.map { ["-P", String($0)] } ?? []
        let r = run("/usr/bin/sftp", sshOptions + port + ["-b", "-", host.destination],
                    input: commands.joined(separator: "\n") + "\n")
        guard r.status == 0 else { throw SFTPError(message: Self.clean(r.err, fallback: "sftp-Fehler \(r.status)")) }
        return String(decoding: r.out, as: UTF8.self)
    }

    /// In Anführungszeichen wertet sftp keine Platzhalter (* ? [) aus; nur \ und " werden maskiert
    static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func clean(_ text: String, fallback: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("sftp>") && !$0.hasPrefix("Warning: Permanently added") }
        return lines.isEmpty ? fallback : lines.suffix(3).joined(separator: "\n")
    }

    // MARK: Operationen

    func pwd(_ path: String?) throws -> String {
        let out = try sftp((path.map { ["cd \(Self.q($0))"] } ?? []) + ["pwd"])
        for line in out.split(separator: "\n") where line.hasPrefix("Remote working directory: ") {
            return String(line.dropFirst("Remote working directory: ".count))
        }
        throw SFTPError(message: "Startordner nicht ermittelbar")
    }

    func list(_ path: String) throws -> [RemoteEntry] {
        Self.parse(try sftp(["cd \(Self.q(path))", "ls -lan"]))
    }

    func mkdir(_ path: String) throws { try sftp(["mkdir \(Self.q(path))"]) }
    func rename(_ from: String, _ to: String) throws { try sftp(["rename \(Self.q(from)) \(Self.q(to))"]) }

    /// Löscht endgültig (Server haben keinen Papierkorb); Ordner rekursiv, Links werden nicht verfolgt
    func remove(_ path: String, isDir: Bool) throws {
        guard isDir else { try sftp(["rm \(Self.q(path))"]); return }
        var cmds: [String] = []
        func walk(_ dir: String) throws {
            for e in try list(dir) {
                let p = Self.join(dir, e.name)
                if e.isDir && !e.isLink { try walk(p) } else { cmds.append("rm \(Self.q(p))") }
            }
            cmds.append("rmdir \(Self.q(dir))")
        }
        try walk(path)
        try sftp(cmds)
    }

    func download(_ remote: String, to local: URL) throws {
        try sftp(["get -pR \(Self.q(remote)) \(Self.q(local.path))"])
    }

    func upload(_ local: URL, to remote: String) throws {
        try sftp(["put -pR \(Self.q(local.resolvingSymlinksInPath().path)) \(Self.q(remote))"])
    }

    func downloadToTemp(_ remote: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacCommander-Server/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let local = dir.appendingPathComponent((remote as NSString).lastPathComponent)
        try download(remote, to: local)
        return local
    }

    /// Befehl der Befehlszeile auf dem Server ausführen
    func exec(_ command: String, in path: String) -> String {
        let port = host.port.map { ["-p", String($0)] } ?? []
        do { try ensureMaster() } catch { return "Fehler: \(error.localizedDescription)\n" }
        let r = run("/usr/bin/ssh", sshOptions + port + [host.destination, "cd \(Self.shq(path)) && \(command)"])
        return String(decoding: r.out, as: UTF8.self) + r.err
    }

    /// Befehlszeile für eine interaktive ssh-Sitzung im Terminal (nutzt die bestehende Verbindung)
    func sshCommand(cd path: String) -> String {
        let port = host.port.map { ["-p", String($0)] } ?? []
        let args = ["/usr/bin/ssh"] + sshOptions + port + ["-t", host.destination, "cd \(Self.shq(path)) && exec \"$SHELL\" -l"]
        return args.map(Self.shq).joined(separator: " ")
    }

    func disconnect() {
        let port = host.port.map { ["-p", String($0)] } ?? []
        _ = run("/usr/bin/ssh", sshOptions + port + ["-O", "exit", host.destination])
    }

    static func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    // MARK: Ausgabe von „ls -lan“ lesen

    private static let lineRegex = try! NSRegularExpression(
        pattern: #"^([-dlcbps])([-rwxsStT]{9})\S*\s+\S+\s+\S+\s+\S+\s+(\d+)\s+([A-Z][a-z]{2})\s+(\d{1,2})\s+(\d{1,2}:\d{2}|\d{4})\s(.+)$"#)
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func parse(_ output: String) -> [RemoteEntry] {
        var result: [RemoteEntry] = []
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        for raw in output.split(separator: "\n") {
            let line = String(raw)
            guard !line.hasPrefix("sftp>"),
                  let m = lineRegex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
            func g(_ i: Int) -> String { String(line[Range(m.range(at: i), in: line)!]) }
            let name = g(7)
            if name == "." || name == ".." { continue }
            let type = g(1), perms = Array(g(2))
            var mode: UInt16 = 0
            for (i, ch) in perms.enumerated() where ch != "-" && ch != "S" && ch != "T" { mode |= 1 << (8 - i) }
            var comps = DateComponents()
            comps.month = (months.firstIndex(of: g(4)) ?? 0) + 1
            comps.day = Int(g(5))
            let t = g(6)
            if t.contains(":") {
                let hm = t.split(separator: ":")
                comps.hour = Int(hm[0]); comps.minute = Int(hm[1])
                comps.year = cal.component(.year, from: now)
                if let d = cal.date(from: comps), d > now.addingTimeInterval(86400) { comps.year! -= 1 }
            } else { comps.year = Int(t) }
            result.append(RemoteEntry(name: name, isDir: type == "d", isLink: type == "l", size: Int64(g(3)) ?? 0,
                                      modified: cal.date(from: comps), mode: mode))
        }
        return result
    }
}

/// Kleines Hilfsskript für ssh: zeigt Passwort- und Bestätigungsabfragen als macOS-Dialog
enum Askpass {
    static let path: String = {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mc-askpass.sh")
        let script = #"""
        #!/bin/sh
        # MacCommander: Abfrage für ssh (Passwort, Passphrase, Hostschlüssel). Nichts wird gespeichert.
        exec /usr/bin/osascript - "$1" <<'APPLESCRIPT'
        on run argv
            set p to item 1 of argv
            set geheim to (p contains "assword" or p contains "assphrase" or p contains "PIN")
            try
                if geheim then
                    set r to display dialog p default answer "" with hidden answer with title "MacCommander – Anmeldung" buttons {"Abbrechen", "OK"} default button "OK" cancel button "Abbrechen" with icon note
                else
                    set r to display dialog p default answer "" with title "MacCommander – Server bestätigen" buttons {"Abbrechen", "OK"} default button "OK" cancel button "Abbrechen" with icon caution
                end if
                return text returned of r
            on error
                error number 1
            end try
        end run
        APPLESCRIPT
        """#
        try? script.write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o700)
        return url.path
    }()
}
