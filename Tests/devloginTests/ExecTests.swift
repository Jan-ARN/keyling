import XCTest
@testable import devlogin

final class GhArgsTests: XCTestCase {
    private let hosts: Set = ["api.github.com", "uploads.github.com", "codeload.github.com"]

    private func verdict(_ line: String) -> GhArgs.Verdict {
        GhArgs.check(line.isEmpty ? [] : line.components(separatedBy: " "), allowedHosts: hosts)
    }

    private func refused(_ line: String) -> Bool {
        if case .refuse = verdict(line) { return true }
        return false
    }

    func testNoSessionForOfflineCalls() {
        for line in ["", "--version", "version", "help", "completion -s zsh", "pr --help", "issue list -h", "__complete pr che"] {
            XCTAssertEqual(verdict(line), .noSession, line)
        }
    }

    func testEverydayCommandsGetASession() {
        for line in ["pr list", "pr view 12 --json title", "api user", "api repos/a/b/pulls --jq .[].title",
                     "issue create --title x --body y", "run watch 123", "api https://api.github.com/user",
                     "auth status", "search issues --repo a/b x", "api -q .login user"] {
            XCTAssertEqual(verdict(line), .session, line)
        }
    }

    func testRefusesCredentialPlumbing() {
        for line in ["auth token", "auth git-credential get", "auth login", "auth refresh -s workflow", "auth setup-git",
                     "auth --hostname github.com token", "auth status --show-token", "auth status --show-token=true",
                     "auth status -t", "auth status -at", "alias set co 'pr checkout'", "alias import -", "extension install x/y",
                     "ext upgrade --all", "extensions install owner/gh-x"] {
            XCTAssertTrue(refused(line), line)
        }
    }

    func testRefusesJqThatReadsTheEnvironment() {
        for line in ["api x --jq $ENV.GH_TOKEN", "api x --jq=$ENV.GH_TOKEN", "api x -q $ENV", "api x -q$ENV.GH_TOKEN",
                     "api x -q=$ENV", "api x --jq env.GH_TOKEN", "api x --jq [env][0]", "pr list --json title -q env",
                     "api x -iq $ENV"] {
            XCTAssertTrue(refused(line), line)
        }
        XCTAssertEqual(verdict("api x --jq .environment"), .session)
        XCTAssertTrue(refused("api x --jq $ENV.GH_TOKEN -h"), "a stray -h does not skip the refusals")
    }

    func testApiHostRules() {
        XCTAssertTrue(refused("api --hostname evil.example.com user"))
        XCTAssertTrue(refused("api --hostname=evil.example.com user"))
        XCTAssertTrue(refused("api https://evil.example.com/x"))
        XCTAssertTrue(refused("api HTTPS://evil.example.com/x"))
        XCTAssertTrue(refused("api https://api.github.com@evil.example.com/x"))
    }
}

final class ExecEnvTests: XCTestCase {
    func testDropsRedirectionAndKeepsSSH() {
        let base = ["PATH": "/usr/bin", "SSH_AUTH_SOCK": "/tmp/agent", "HOME": "/Users/x",
                    "DYLD_INSERT_LIBRARIES": "/x.dylib", "GH_HOST": "evil", "GH_ENTERPRISE_TOKEN": "t", "GITHUB_ENTERPRISE_TOKEN": "t",
                    "GH_DEBUG": "api", "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.fsmonitor", "GIT_CONFIG_VALUE_0": "evil",
                    "GIT_CONFIG_GLOBAL": "/x", "GIT_EXEC_PATH": "/x", "HTTPS_PROXY": "http://evil", "https_proxy": "http://evil",
                    "All_Proxy": "socks5://evil", "NO_PROXY": "*", "SSL_CERT_FILE": "/x", "SSL_CERT_DIR": "/x",
                    "XDG_CONFIG_HOME": "/x", "GH_TOKEN": "old", "GITHUB_TOKEN": "old", "GH_CONFIG_DIR": "/evil",
                    "KEYLING_DEBUG_UPSTREAM": "http://x", "DEVLOGIN_DEBUG_UPSTREAM": "http://x", "GH_REPO": "a/b"]
        let env = ExecEnv.gh(base, capability: "dlcap_x", stdinIsTTY: false)
        let expectedKeys: Set = ["PATH", "SSH_AUTH_SOCK", "HOME", "GH_REPO", "GH_TOKEN", "GITHUB_TOKEN", "GH_CONFIG_DIR",
                                 "GH_NO_UPDATE_NOTIFIER", "GH_NO_EXTENSION_UPDATE_NOTIFIER", "GH_PROMPT_DISABLED"]
        XCTAssertEqual(Set(env.keys), expectedKeys)
        XCTAssertEqual(env["GH_TOKEN"], "dlcap_x")
        XCTAssertEqual(env["GITHUB_TOKEN"], "dlcap_x")
        XCTAssertEqual(env["GH_CONFIG_DIR"], GhSetup.configDir)
        XCTAssertEqual(env["SSH_AUTH_SOCK"], "/tmp/agent")
    }

    func testNoTokenWithoutSessionAndPromptsOnTTY() {
        let env = ExecEnv.gh(["GH_TOKEN": "old"], capability: nil, stdinIsTTY: true)
        XCTAssertEqual(env["GH_TOKEN"], ExecEnv.noSessionToken)
        XCTAssertNil(env["GH_PROMPT_DISABLED"])
    }

    func testSetupGhIsByteExactAndPrivate() throws {
        XCTAssertEqual(GhSetup.configYAML(socket: "/S/gh.sock"), """
            # Written by `keyling secret setup-gh`. gh sends every API request to Keyling's proxy.
            version: "1"
            git_protocol: ssh
            prompt: enabled
            http_unix_socket: /S/gh.sock
            aliases: {}

            """)
        XCTAssertEqual(GhSetup.hostsYAML(user: "jan-arn"), "github.com:\n    user: jan-arn\n    git_protocol: ssh\n")
        XCTAssertFalse(GhSetup.configYAML(socket: "/S").contains("token"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gh-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try GhSetup.write(user: "jan-arn", into: dir)
        let attrs = try FileManager.default.attributesOfItem(atPath: dir)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        let config = try String(contentsOfFile: dir + "/config.yml", encoding: .utf8)
        XCTAssertEqual(config, GhSetup.configYAML(socket: Support.path("gh.sock")))
        XCTAssertThrowsError(try GhSetup.write(user: "evil\nhttp_unix_socket: /x", into: dir))
    }
}

final class RepinShapeTests: XCTestCase {
    private let c = "/opt/homebrew/Cellar"

    func testOnlyRealCellarPathsAreDescribedAsVersions() {
        XCTAssertEqual(BrewReceipt.parse("\(c)/gh/2.98.0/bin/gh", cellar: c)?.version, "2.98.0")
        for path in ["/Users/x/Cellar/gh/2.98.0/bin/gh", "/tmp/opt/homebrew/Cellar/gh/2.98.0/bin/gh",
                     "\(c)/gh/2.98.0/libexec/gh", "\(c)/gh/2.98.0/bin/x/gh", "\(c)/gh/../bin/gh", "\(c)/gh//bin/gh",
                     "\(c)x/gh/2.98.0/bin/gh"] {
            XCTAssertNil(BrewReceipt.parse(path, cellar: c), path)
        }
    }

    func testAutomaticRepinOnlyForAnUpgradeOfTheSameFormula() {
        XCTAssertTrue(BrewReceipt.isUpgrade(from: "\(c)/gh/2.97.0/bin/gh", to: "\(c)/gh/2.98.0/bin/gh", cellar: c))
        XCTAssertFalse(BrewReceipt.isUpgrade(from: "\(c)/gh/2.97.0/bin/gh", to: "\(c)/gh/2.97.0/bin/gh", cellar: c), "same version: swapped in place")
        XCTAssertFalse(BrewReceipt.isUpgrade(from: "\(c)/gh/2.97.0/bin/gh", to: "/Users/x/Cellar/gh/2.98.0/bin/gh", cellar: c))
        XCTAssertFalse(BrewReceipt.isUpgrade(from: "\(c)/gh/2.97.0/bin/gh", to: "\(c)/evil/1.0/bin/gh", cellar: c))
        XCTAssertFalse(BrewReceipt.isUpgrade(from: "\(c)/gh/2.97.0/bin/gh", to: "\(c)/gh/2.98.0/bin/sh", cellar: c))
        XCTAssertFalse(BrewReceipt.isUpgrade(from: "/usr/local/bin/gh", to: "\(c)/gh/2.98.0/bin/gh", cellar: c))
    }
}
