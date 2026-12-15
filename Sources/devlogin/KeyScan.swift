import Darwin
import Foundation

/// Finds keys saved in plain text (old Claude Code chats, shell history, downloads, `.env` files)
/// with trufflehog, and blanks the copies in Claude Code's own history on request.
///
/// A key's value never leaves this process: trufflehog runs with `--no-verification` (so it never
/// sends a key to GitHub, PostHog or anyone to test it) and `--no-update`; its `Raw` field is read
/// only to fingerprint and locate the key, then dropped. What is printed, saved and shown is the
/// key type, the file, the line and an 8-character fingerprint.
enum KeyScan {
    struct Finding: Codable, Equatable, Hashable {
        var detector: String
        var file: String
        var line: Int
        /// First 8 hex characters of the key's SHA-256: the same key in two files has the same one.
        var fingerprint: String
    }

    struct Report: Codable, Equatable {
        var date: Date
        var findings: [Finding]
        var error: String? = nil

        /// One entry per key, with every file it is in, in file order.
        var keys: [(fingerprint: String, detector: String, places: [Finding])] {
            var order: [String] = []
            var byKey: [String: [Finding]] = [:]
            for f in findings {
                if byKey[f.fingerprint] == nil { order.append(f.fingerprint) }
                byKey[f.fingerprint, default: []].append(f)
            }
            return order.map { ($0, byKey[$0]![0].detector, byKey[$0]!) }
        }

        static func == (a: Report, b: Report) -> Bool { a.date == b.date && a.findings == b.findings && a.error == b.error }
    }

    /// A finding while the scan still holds the key, for `--redact`. Never stored or printed.
    struct Located {
        var finding: Finding
        var raw: Data
    }

    static var reportPath: String { Support.path("key-scan.json") }

    /// trufflehog runs this process started. Watch (in the same app process) skips exactly these;
    /// one started by the `keyling scan` CLI is another process's and is judged like any scanner.
    private static let ownLock = NSLock()
    private static var own = Set<Int32>()
    static func isOwnScan(_ pid: Int32) -> Bool { ownLock.withLock { own.contains(pid) } }

    #if DEBUG
    static func markOwnForTests(_ pid: Int32) { ownLock.withLock { _ = own.insert(pid) } }
    static func unmarkOwnForTests(_ pid: Int32) { ownLock.withLock { _ = own.remove(pid) } }
    #endif

    // MARK: Where to look

    /// Places where keys end up by accident: Claude Code's chats and pastes, shell history,
    /// downloads, notes. Scanned whole.
    static func homeRoots(home: String) -> [String] {
        [".claude", ".claude.json", ".zsh_history", ".bash_history", ".local/share/atuin", ".config", ".npmrc", ".netrc",
         "Downloads", "Desktop", "Documents"]
            .map { home + "/" + $0 }
            .filter { FileManager.default.fileExists(atPath: $0) }
            + ["/private/tmp/claude-\(getuid())"].filter { FileManager.default.fileExists(atPath: $0) }
    }

    /// Folders that are big and full of other people's test fixtures, or Keyling's own data.
    static let excludePatterns = [
        #"/node_modules/"#, #"/\.git/"#, #"/\.build/"#, #"/build/"#, #"/dist/"#, #"/Pods/"#, #"/DerivedData/"#,
        #"/\.gradle/"#, #"/\.next/"#, #"/\.cache/"#,
        #"/\.claude/plugins/"#, #"/\.claude/statsig/"#,
        #"/Library/Application Support/DevLogin"#,
    ]

    /// In the code folder only the files where keys are saved on purpose: a whole-repo scan would
    /// report every test fixture.
    static let workspaceIncludePatterns = [
        #"(^|/)\.env(\.[^/]*)?$"#, #"(^|/)\.npmrc$"#, #"(^|/)\.netrc$"#, #"\.(pem|p8|p12|key)$"#,
        #"(^|/)(credentials|secrets?)(\.[a-z]+)?$"#, #"(^|/)local\.properties$"#,
    ]

    // MARK: trufflehog

    /// Homebrew's trufflehog, resolved to its real file inside the Cellar, or nil.
    static func trufflehog() -> String? {
        for link in ["/opt/homebrew/bin/trufflehog", "/usr/local/bin/trufflehog"] {
            let real = URL(fileURLWithPath: link).resolvingSymlinksInPath().path
            if (real.hasPrefix("/opt/homebrew/Cellar/trufflehog/") || real.hasPrefix("/usr/local/Cellar/trufflehog/")),
               FileManager.default.isExecutableFile(atPath: real) { return real }
        }
        return nil
    }

    static func arguments(roots: [String], excludeFile: String, includeFile: String?) -> [String] {
        ["filesystem", "--no-verification", "--no-update", "--json", "--no-color", "--exclude-paths", excludeFile]
            + (includeFile.map { ["--include-paths", $0] } ?? []) + roots
    }

    /// Offline, trufflehog can't test a match, and its 800 detectors then report every UUID or
    /// 40-character string as a Box, TLy or old npm token: about 1,300 false hits on the user's Mac. Only
    /// keys with a shape of their own count, and only services the user or a stealer would care about.
    /// Not GoogleGeminiAPIKey: it matches every `AIza…` key, and most are public by design (the
    /// ones in Google's own web pages, Firebase keys inside an app). Offline there is no telling a
    /// Gemini key apart; 13 such keys from saved developer.android.com pages alerted at once.
    static let detectors: Set = [
        "github", "githuboauth2", "githubapp", "posthog", "posthogapp", "anthropic", "openai",
        "aws", "awssessionkey", "slack", "slackwebhook", "discordwebhook", "privatekey", "stripe", "gcp",
        "sentrytoken", "grafana", "grafanaserviceaccount", "sendgrid",
    ]
    /// Detectors that also match an old, shapeless format: keep only the new prefixed one.
    static let prefixOnly: [String: [String]] = ["npmtoken": ["npm_"], "dockerhub": ["dckr_pat_"], "hubspotapikey": ["pat-"],
                                                 "gitlab": ["glpat-"]]

    static func isRelevant(detector: String, raw: String) -> Bool {
        let d = detector.lowercased()
        if detectors.contains(d) { return true }
        if let prefixes = prefixOnly[d] { return prefixes.contains { raw.hasPrefix($0) } }
        return false
    }

    /// Reads one line of trufflehog's JSON output into a finding plus the raw key. Lines that are
    /// not findings (logs, summaries) give nil.
    static func parse(_ line: Data) -> Located? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let detector = object["DetectorName"] as? String,
              let raw = object["Raw"] as? String, !raw.isEmpty, isRelevant(detector: detector, raw: raw),
              let data = (object["SourceMetadata"] as? [String: Any])?["Data"] as? [String: Any],
              let fs = data["Filesystem"] as? [String: Any],
              let file = fs["file"] as? String
        else { return nil }
        let line = (fs["line"] as? Int) ?? (fs["line"] as? NSNumber)?.intValue ?? 0
        let bytes = Data(raw.utf8)
        return Located(finding: Finding(detector: detector, file: file, line: line, fingerprint: String(FillTools.sha256(raw).prefix(8))),
                       raw: bytes)
    }

    /// Runs trufflehog once over `roots`. stderr (its logs) is discarded; nothing is written to disk
    /// but the two pattern files, which hold only folder patterns.
    static func run(roots: [String], include: [String]?) throws -> [Located] {
        guard !roots.isEmpty else { return [] }
        guard let binary = trufflehog() else {
            throw CLIError("trufflehog is not installed (brew install trufflehog)")
        }
        let dir = Home.temporary.appendingPathComponent("keyling-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let excludeFile = dir.appendingPathComponent("exclude.txt").path
        try (excludePatterns + WatchDecoys.keyScanExcludes).joined(separator: "\n").write(toFile: excludeFile, atomically: true, encoding: .utf8)
        var includeFile: String?
        if let include {
            includeFile = dir.appendingPathComponent("include.txt").path
            try include.joined(separator: "\n").write(toFile: includeFile!, atomically: true, encoding: .utf8)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments(roots: roots, excludeFile: excludeFile, includeFile: includeFile)
        process.environment = ["HOME": Home.path, "PATH": "/usr/bin:/bin", "TMPDIR": Home.temporary.path]
        process.currentDirectoryURL = dir
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let pid = process.processIdentifier
        ownLock.withLock { _ = own.insert(pid) }
        defer { ownLock.withLock { _ = own.remove(pid) } }
        var found: [Located] = []
        var buffer = Data()
        let handle = out.fileHandleForReading
        while case let chunk = handle.availableData, !chunk.isEmpty {
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if let hit = parse(Data(line)) { found.append(hit) }
            }
        }
        if let hit = parse(buffer) { found.append(hit) }
        buffer.resetBytes(in: buffer.startIndex..<buffer.endIndex)
        process.waitUntilExit()
        guard process.terminationStatus == 0 || process.terminationStatus == 183 else { // 183: found results (with --fail)
            throw CLIError("trufflehog stopped with status \(process.terminationStatus)")
        }
        return found
    }

    /// Roots this process may read. Desktop, Documents and Downloads need a macOS permission for
    /// the app that started the scan; without it trufflehog would skip them silently, so they are
    /// checked here and named in the report instead.
    static func readable(_ roots: [String]) -> (ok: [String], denied: [String]) {
        var ok: [String] = [], denied: [String] = []
        for root in roots {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir) else { continue }
            let readable = isDir.boolValue ? (try? FileManager.default.contentsOfDirectory(atPath: root)) != nil
                                           : FileManager.default.isReadableFile(atPath: root)
            if readable { ok.append(root) } else { denied.append(root) }
        }
        return (ok, denied)
    }

    /// Roots the last `scan` could not read.
    private(set) static var lastDenied: [String] = []

    /// The whole scan: home roots, then `.env`-like files in the code folders.
    static func scan(home: String = Home.path, extra: [String] = []) throws -> [Located] {
        let (roots, denied) = readable(homeRoots(home: home) + extra)
        lastDenied = denied
        var all = try run(roots: roots, include: nil)
        let codeFolders = CodeFolders.absolute(home: home).filter { FileManager.default.fileExists(atPath: $0) }
        if !codeFolders.isEmpty {
            all += try run(roots: codeFolders, include: workspaceIncludePatterns)
        }
        // Same key, same file, same line once.
        var seen = Set<Finding>()
        return all.filter { seen.insert($0.finding).inserted }
    }

    static func report(_ located: [Located], date: Date = Date(), denied: [String] = []) -> Report {
        Report(date: date, findings: located.map(\.finding).sorted { ($0.fingerprint, $0.file, $0.line) < ($1.fingerprint, $1.file, $1.line) },
               error: denied.isEmpty ? nil : "Could not read: " + denied.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
    }

    static func save(_ report: Report) {
        try? Support.ensureFolder()
        WatchFiles.save(report, to: reportPath)
    }

    static func loadReport() -> Report? { WatchFiles.load(Report.self, from: reportPath) }

    // MARK: Redacting Claude Code's history

    /// Claude Code's own history, where pasted keys end up. Only these files are ever redacted:
    /// a key in `.env` or a download is the user's to move, not Keyling's to change.
    static func isClaudeHistory(_ path: String, home: String) -> Bool {
        let claude = home + "/.claude/"
        return [claude + "projects/", claude + "file-history/", claude + "paste-cache/", claude + "shell-snapshots/",
                claude + "todos/", claude + "tasks/", "/private/tmp/claude-\(getuid())/"].contains { path.hasPrefix($0) }
            || path == claude + "history.jsonl"
    }

    /// What replaces a key: its prefix (`phx_`, `ghp_`), then REDACTED, padded to the same length,
    /// so the file keeps its size and every other byte stays where it was.
    static func replacement(for raw: Data) -> Data {
        let text = String(decoding: raw, as: UTF8.self)
        var prefix = ""
        if let cut = text.prefix(12).firstIndex(where: { $0 == "_" || $0 == "-" }) { prefix = String(text[...cut]) }
        var out = Data((prefix + "REDACTED").utf8)
        if out.count < raw.count { out.append(Data(repeating: UInt8(ascii: "x"), count: raw.count - out.count)) }
        return out.prefix(raw.count)
    }

    /// Overwrites every copy of each key in the file, in place and at the same length (pwrite):
    /// Claude Code keeps appending to history.jsonl and to an open chat, so the file is never
    /// replaced or truncated. No backup is kept; a backup would be one more copy of the key.
    @discardableResult
    static func redact(file: String, raws: [Data]) throws -> Int {
        guard let data = FileManager.default.contents(atPath: file) else { return 0 }
        let fd = open(file, O_WRONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw CLIError("can't open \(file) for writing") }
        defer { close(fd) }
        var count = 0
        for raw in Set(raws) where raw.count >= 8 {
            let with = replacement(for: raw)
            var from = data.startIndex
            while let range = data.range(of: raw, in: from..<data.endIndex) {
                let written = with.withUnsafeBytes { pwrite(fd, $0.baseAddress, with.count, off_t(range.lowerBound - data.startIndex)) }
                guard written == with.count else { throw CLIError("could not write \(file)") }
                count += 1
                from = range.upperBound
            }
        }
        return count
    }

    // MARK: CLI

    static let usage = """
      keyling scan [--redact] [<path>...]
          Looks for keys saved in plain text: Claude Code's chats and pastes, shell history, Downloads,
          Desktop, Documents, and .env-like files in your code folders. Shows key type, file and
          line, never the key. trufflehog runs offline (--no-verification): no key is sent anywhere.
          --redact  also blanks every copy in Claude Code's history (~/.claude chats, pastes, file
                    history). Rotate a real key first: blanking it here doesn't undo what was sent.
    """

    static func main(_ raw: [String]) throws {
        // A misspelled option must not start a scan that takes minutes.
        if let unknown = raw.first(where: { $0.hasPrefix("-") && $0 != "--redact" }) {
            throw CLIError("unknown option \(unknown). Run `keyling scan --help`.", kind: .usage)
        }
        let redactAll = raw.contains("--redact")
        let extra = raw.filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0).standardized.path }
        let home = Home.path
        print("Scanning… (takes a few minutes; trufflehog runs offline)")
        let located = try scan(home: home, extra: extra)
        let report = report(located, denied: lastDenied)
        save(report)
        let short = { (path: String) in path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path }
        if !lastDenied.isEmpty {
            print("Not scanned (macOS didn't allow it): \(lastDenied.map(short).joined(separator: ", "))")
        }
        if report.findings.isEmpty {
            print("No keys found in plain text.")
            return
        }
        let keys = report.keys
        print("\(keys.count) key\(keys.count == 1 ? "" : "s") in plain text:\n")
        for key in keys {
            print("  \(key.detector) key #\(key.fingerprint)")
            for place in key.places.prefix(6) { print("      \(short(place.file)):\(place.line)") }
            if key.places.count > 6 { print("      … and \(key.places.count - 6) more") }
        }
        guard redactAll else {
            print("\nRotate any real key, then run `keyling scan --redact` to blank the copies in Claude Code's history.")
            return
        }
        var byFile: [String: [Data]] = [:]
        for l in located where isClaudeHistory(l.finding.file, home: home) { byFile[l.finding.file, default: []].append(l.raw) }
        var total = 0
        for (file, raws) in byFile { total += try redact(file: file, raws: raws) }
        print("\nBlanked \(total) cop\(total == 1 ? "y" : "ies") in \(byFile.count) file\(byFile.count == 1 ? "" : "s") of Claude Code's history.")
        let left = located.filter { !isClaudeHistory($0.finding.file, home: home) }.map(\.finding.file)
        if !left.isEmpty { print("Left alone (yours to move into Keyling): \(Set(left).count) other file\(Set(left).count == 1 ? "" : "s").") }
    }
}
