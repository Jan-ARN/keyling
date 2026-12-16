import XCTest
@testable import Keyling

/// The secret-file rules as profile text. Never runs sandbox-exec, so it also runs inside a sandbox.
final class SecretReadsTests: XCTestCase {
    private let home = "/Users/me"
    private let support = "/Users/me/Library/Application Support/Keyling"

    private func denied(_ relative: String, exceptions: [String] = []) -> Bool {
        SecretReads.isDenied(home + "/" + relative, home: home, exceptions: exceptions)
    }

    func testWhatIsDenied() {
        for path in ["workspace/app/.env", "workspace/app/.env.local", "workspace/a/b/.env.production", "workspace/.env",
                     "workspace/app/.ENV", ".ssh/id_ed25519", ".ssh/id_rsa", ".ssh/work_key", ".ssh/keys/id_deploy",
                     ".ssh/keys/server.pem", ".SSH/ID_ED25519", ".aws/credentials", ".config/gh/hosts.yml", ".netrc",
                     ".git-credentials", ".docker/config.json", ".kube/config", ".gnupg/private-keys-v1.d/x.key",
                     ".config/op/config", ".claude-mem/claude-mem.db", ".local/share/atuin/key"] {
            XCTAssertTrue(denied(path), path)
        }
    }

    func testWhatStaysReadable() {
        for path in [".npmrc", ".ssh/id_ed25519.pub", ".ssh/keys/id_deploy.pub", ".ssh/config", ".ssh/known_hosts",
                     ".ssh/known_hosts.old", ".ssh/allowed_signers", ".ssh/agent", ".ssh/agent/s.abc.agent.def",
                     ".config/op/op-daemon.sock", "workspace/app/.env.example", "workspace/app/.env.sample",
                     "workspace/app/.env.template", "workspace/app/.envrc", "workspace/app/src/env.ts", ".gitconfig",
                     ".gnupg/pubring.kbx", ".android/adbkey", "Library/Keychains/login.keychain-db", "workspace/app/package.json",
                     ".config/web-app/web-app.zsh", ".config/web-app/me.env"] {
            XCTAssertFalse(denied(path), path)
        }
    }

    func testExceptionsOpenOnlyTheirPath() {
        let exception = home + "/workspace/app/.env.development"
        XCTAssertFalse(denied("workspace/app/.env.development", exceptions: [exception]))
        XCTAssertTrue(denied("workspace/app/.env", exceptions: [exception]))
        XCTAssertFalse(denied("workspace/fake/.env", exceptions: [home + "/workspace/fake"]))
        XCTAssertTrue(denied("workspace/fake2/.env", exceptions: [home + "/workspace/fake"]))
    }

    func testProfileOrder() {
        let exception = home + "/workspace/app/.env.development"
        let text = ShellSandbox.profile(home: home, support: support, secretReadExceptions: [exception])
        let deny = try! XCTUnwrap(text.range(of: "(deny file-read-data file-link file-clone ")).lowerBound
        let readable = try! XCTUnwrap(text.range(of: "(allow file-read-data file-link file-clone (regex")).lowerBound
        let allowed = try! XCTUnwrap(text.range(of: "(allow file-read-data file-link file-clone (subpath \"\(exception)\"))")).lowerBound
        let passes = try! XCTUnwrap(text.range(of: "(deny file-read* (subpath \"\(support)/delete-passes\"))")).lowerBound
        XCTAssertLessThan(deny, readable)
        XCTAssertLessThan(readable, allowed, "an exception must come after the denial: the last match wins")
        XCTAssertLessThan(allowed, passes, "no exception may open the delete passes")
        XCTAssertTrue(text.contains(#"[sS][sS][hH]/"#), "case-insensitive like APFS")
        XCTAssertFalse(text.contains("npmrc"), "~/.npmrc holds the npm release-age guard")
        XCTAssertFalse(text.contains("Keychains"), "the keychain is read in-process; denying it breaks security and gh")
    }

    /// sandbox-exec compiles the profile before applying it; nested, only applying fails (71).
    func testProfileCompiles() throws {
        let text = ShellSandbox.profile(home: home, support: support, secretReadExceptions: [home + "/workspace/a b/\"q\".env"])
            + "\n" + DeleteGuard.sandboxProfile(writable: "/tmp/x")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", text, "/usr/bin/true"]
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(p.terminationStatus == 0 || message.contains("sandbox_apply"), message)
    }

    func testHooksMayReadOnlyClaudeMem() {
        let bash = ShellSandbox.profile(home: home, support: support, secretReadExceptions: [])
        let hook = ShellSandbox.profile(home: home, support: support, secretReadExceptions: [], hook: true)
        XCTAssertTrue(bash.contains(SecretReads.caseless("claude-mem")))
        XCTAssertFalse(hook.contains(SecretReads.caseless("claude-mem")))
        XCTAssertTrue(hook.contains(#"[sS][sS][hH]/"#))
        XCTAssertTrue(hook.contains("(deny file-read* (subpath \"\(support)/delete-passes\"))"))
    }

    func testExceptionsFileAndSupportFolderAreWriteProtected() {
        let text = ShellSandbox.profile(home: home, support: support, secretReadExceptions: [])
        XCTAssertTrue(ShellSandbox.isProtected(support + "/" + SecretReads.exceptionsName, home: home, support: support))
        XCTAssertTrue(ShellSandbox.isProtected(support + "/" + CodeFolders.fileName, home: home, support: support),
                      "the code folders decide where .env files are guarded")
        XCTAssertTrue(text.contains(SecretReads.caseless(NSRegularExpression.escapedPattern(for: support + "/" + CodeFolders.fileName))))
        let allowSupport = try! XCTUnwrap(text.range(of: "(subpath \"\(support)\")")).lowerBound
        let denyRename = try! XCTUnwrap(text.range(of: "(deny file-write-unlink (literal \"\(support)\"))")).lowerBound
        XCTAssertLessThan(allowSupport, denyRename)
    }

    func testRegexesCompileAndMatchCaseInsensitively() throws {
        for regex in SecretReads.deniedRegexes(home: home) + SecretReads.readableRegexes(home: home) {
            XCTAssertNoThrow(try NSRegularExpression(pattern: regex), regex)
            XCTAssertFalse(regex.contains("\""), regex)
        }
        XCTAssertEqual(SecretReads.caseless(#"\.ssh/[^/]+"#), #"\.[sS][sS][hH]/[^/]+"#)
    }

    func testExceptionPathResolvesSymlinks() throws {
        let tmp = DeleteGuard.canonical(NSTemporaryDirectory()) + "/secret-reads-\(UUID().uuidString)"
        let main = tmp + "/workspace/app", worktree = tmp + "/workspace/app-wt"
        try FileManager.default.createDirectory(atPath: main, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: worktree, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        FileManager.default.createFile(atPath: main + "/.env", contents: Data("A=1".utf8))
        try FileManager.default.createSymbolicLink(atPath: worktree + "/.env", withDestinationPath: main + "/.env")
        let fakeSupport = tmp + "/support"
        XCTAssertEqual(try SecretReads.exceptionPath(worktree + "/.env", home: tmp, support: fakeSupport), main + "/.env")
        XCTAssertThrowsError(try SecretReads.exceptionPath(tmp, home: tmp, support: fakeSupport), "home itself")
        XCTAssertThrowsError(try SecretReads.exceptionPath("/", home: tmp, support: fakeSupport))
        XCTAssertThrowsError(try SecretReads.exceptionPath(worktree + "/missing", home: tmp, support: fakeSupport))
    }

    func testStoreDropsExpiredAndFailsClosed() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("exceptions-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        var list = SecretReads.adding("/a", lifetime: .hour, to: [], now: now.addingTimeInterval(-7200))
        list = SecretReads.adding("/b", lifetime: .forever, to: list, now: now)
        list = SecretReads.adding("/c", lifetime: .day, to: list, now: now)
        try SecretReads.save(list, to: url)
        XCTAssertEqual(SecretReads.load(from: url, now: now).map(\.path), ["/b", "/c"])
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(SecretReads.load(from: url), [])
    }
}
