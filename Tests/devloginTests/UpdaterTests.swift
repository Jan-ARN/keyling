import Foundation
import XCTest
@testable import devlogin

final class UpdaterTests: XCTestCase {
    private let a = String(repeating: "a", count: 40)
    private let b = String(repeating: "b", count: 40)
    private let c = String(repeating: "c", count: 40)
    private let t = String(repeating: "7", count: 40)

    /// git answers by its exact arguments; anything not listed fails, as git would.
    private func fakeGit(_ answers: [String: String]) -> UpdateCheck.Git {
        { answers[$0.joined(separator: " ")] }
    }

    private func checkout(branch: String? = "main", status: String = "", main: String, extra: [String: String] = [:]) -> [String: String] {
        var answers = ["rev-parse --git-dir": ".git", "status --porcelain --untracked-files=all": status,
                       "rev-parse --verify -q refs/heads/main": main]
        if let branch { answers["symbolic-ref --short -q HEAD"] = branch }
        return answers.merging(extra) { $1 }
    }

    // MARK: Stamp

    func testStampParsesWhatBuildShWrites() {
        let stamp = BuildStamp(info: [
            "CFBundleShortVersionString": "1.3.0", "CFBundleVersion": "1",
            "KeylingVersion": "v1.3.0", "KeylingBaseVersion": "v1.3.0", "KeylingCommit": a,
            "KeylingCommitDate": "2026-12-03T10:00:00+01:00", "KeylingBranch": "main", "KeylingDirty": false,
            "KeylingBuiltAt": "2026-12-04T09:12:00Z", "KeylingSource": "/Users/me/workspace/dev-login",
        ])
        XCTAssertEqual(stamp.version, "v1.3.0")
        XCTAssertEqual(stamp.short, "aaaaaaa")
        XCTAssertEqual(stamp.release, SemVer(1, 3, 0))
        XCTAssertNotNil(stamp.commitDate)
        XCTAssertNotNil(stamp.builtAt)
        let text = stamp.versionText(home: "/Users/me")
        XCTAssertTrue(text.hasPrefix("keyling v1.3.0\ncommit aaaaaaa on main, 2026-12-03"), text)
        XCTAssertTrue(text.hasSuffix("source ~/workspace/dev-login"), text)
        XCTAssertFalse(text.contains("uncommitted"))
    }

    func testDevAndDirtyStamp() {
        let stamp = BuildStamp(info: ["KeylingVersion": "dev aaaaaaa", "KeylingBaseVersion": "v1.2.0", "KeylingCommit": a, "KeylingDirty": true])
        XCTAssertEqual(stamp.release, SemVer(1, 2, 0))
        let text = stamp.versionText(home: "/Users/me")
        XCTAssertTrue(text.contains("plus uncommitted changes"), text)
        XCTAssertTrue(text.contains("based on v1.2.0"), text)
        XCTAssertEqual(stamp.sourcePath, BuildStamp.defaultSource)
    }

    func testUnstampedAndBadCommit() {
        let old = BuildStamp(info: ["CFBundleShortVersionString": "1.0", "CFBundleVersion": "1"])
        XCTAssertNil(old.commit)
        XCTAssertTrue(old.versionText().hasPrefix("keyling 1.0 (1)\nno version stamp"))
        XCTAssertNil(BuildStamp(info: ["KeylingCommit": "not-a-sha"]).commit)
    }

    // MARK: Releases

    func testSemVer() {
        XCTAssertEqual(SemVer(tag: "v1.10.0"), SemVer(1, 10, 0))
        XCTAssertNil(SemVer(tag: "v1.2"))
        XCTAssertNil(SemVer(tag: "v1.2.3-beta"))
        XCTAssertNil(SemVer(tag: "1.2.3"))
        XCTAssertLessThan(SemVer(1, 9, 9), SemVer(1, 10, 0))
    }

    func testLsRemoteParsesAnnotatedAndLightweightTags() {
        let text = """
        \(a)\trefs/heads/main
        \(b)\trefs/tags/v1.2.0
        \(c)\trefs/tags/v1.2.0^{}
        \(t)\trefs/tags/v1.10.0
        \(a)\trefs/tags/experiment
        \(a)\trefs/tags/v2.0.0-rc1
        """
        let state = UpdateCheck.parseLsRemote(text)
        XCTAssertEqual(state.main, a)
        XCTAssertEqual(state.releases.map(\.name), ["v1.10.0", "v1.2.0"])
        XCTAssertEqual(state.releases.last?.object, b)
        XCTAssertEqual(state.releases.last?.commit, c)
        XCTAssertEqual(state.releases.first?.commit, t)
    }

    func testNewestReleaseAboveInstalled() {
        let state = RemoteState(main: a, releases: [RemoteRelease(name: "v1.3.0", object: b, commit: c),
                                                    RemoteRelease(name: "v1.2.0", object: a, commit: a)], checkedAt: Date())
        XCTAssertEqual(UpdateCheck.newest(state, installed: BuildStamp(version: "v1.2.0", commit: a))?.name, "v1.3.0")
        XCTAssertNil(UpdateCheck.newest(state, installed: BuildStamp(version: "v1.3.0", commit: c)))
        // Unreleased work on top of the newest release does not nudge.
        XCTAssertNil(UpdateCheck.newest(state, installed: BuildStamp(version: "dev 1234567", baseVersion: "v1.3.0", commit: t)))
        XCTAssertEqual(UpdateCheck.newest(state, installed: BuildStamp(version: "dev 1234567", baseVersion: "v1.2.0", commit: t))?.name, "v1.3.0")
        XCTAssertEqual(UpdateCheck.newest(state, installed: BuildStamp())?.name, "v1.3.0")
        XCTAssertNil(UpdateCheck.newest(RemoteState(main: a, releases: [], checkedAt: Date()), installed: BuildStamp()))
    }

    // MARK: Where to build, and refusals

    func testPlaceNeverPullsADivergedMainOrLeavesTheCheckoutDetached() {
        let clean = CheckoutFacts(branch: "main", main: a)
        XCTAssertEqual(UpdateCheck.place(clean, target: a, mainIsAncestor: true), .checkout)
        XCTAssertEqual(UpdateCheck.place(clean, target: c, mainIsAncestor: true), .fastForward)
        XCTAssertEqual(UpdateCheck.place(clean, target: c, mainIsAncestor: false), .worktree, "diverged or ahead: no pull")
        XCTAssertEqual(UpdateCheck.place(CheckoutFacts(branch: "main", changedFiles: 2, main: a), target: c, mainIsAncestor: true), .worktree)
        XCTAssertEqual(UpdateCheck.place(CheckoutFacts(branch: "feat/x", main: a), target: c, mainIsAncestor: true), .worktree)
    }

    func testLatestMainRefusals() {
        let installed = BuildStamp(version: "v1.2.0", commit: a)
        let dirty = UpdateCheck.latestMainOffer(installed: installed, exists: true,
                                                git: fakeGit(checkout(status: " M build.sh\n?? x.swift", main: b)))
        XCTAssertEqual(dirty?.blockers, ["The checkout has 2 uncommitted changes. Commit or stash them first."])
        let branch = UpdateCheck.latestMainOffer(installed: installed, exists: true, git: fakeGit(checkout(branch: "feat/x", main: b)))
        XCTAssertEqual(branch?.blockers, ["The checkout is on feat/x, not main. Switch to main to build it."])
        let detached = UpdateCheck.latestMainOffer(installed: installed, exists: true, git: fakeGit(checkout(branch: nil, main: b)))
        XCTAssertEqual(detached?.blockers, ["The checkout is not on a branch. Switch to main to build it."])
        let filter = UpdateCheck.latestMainOffer(installed: installed, exists: true,
                                                 git: fakeGit(checkout(main: b, extra: [#"config --local --includes --get-regexp ^filter\."#: "filter.x.smudge evil"])))
        XCTAssertEqual(filter?.blockers, ["The checkout's git config sets a filter. Remove it first."])
        XCTAssertNil(UpdateCheck.latestMainOffer(installed: BuildStamp(commit: b), exists: true, git: fakeGit(checkout(main: b))),
                     "main is what is installed")
        XCTAssertNil(UpdateCheck.latestMainOffer(installed: BuildStamp(commit: c), exists: true,
                                                 git: fakeGit(checkout(main: b, extra: ["merge-base --is-ancestor \(b) \(c)": ""]))),
                     "main is older than what is installed")
        XCTAssertEqual(UpdateCheck.mainBlockers(CheckoutFacts(exists: false), path: "~/workspace/dev-login"),
                       ["Keyling's source folder ~/workspace/dev-login is missing or is not a git checkout."])
    }

    func testReleaseOfferReadsNotesOnlyFromTheTagGitHubListed() {
        let release = RemoteRelease(name: "v1.3.0", object: b, commit: c)
        let log = "\(c)\u{1f}Update from the app\n\(t)\u{1f}Stamp the version"
        var answers = checkout(main: a, extra: [
            "rev-parse --verify -q refs/tags/v1.3.0": b,
            "rev-parse --verify -q refs/tags/v1.3.0^{commit}": c,
            "tag -l --format=%(contents) v1.3.0": "Updates from the app\n\nOne click.\n-----BEGIN SSH SIGNATURE-----\nxyz",
            "cat-file -e \(c)^{commit}": "", "cat-file -e \(a)^{commit}": "",
            "log --format=%H%x1f%s \(a)..\(c)": log,
            "merge-base --is-ancestor \(a) \(c)": "",
            "merge-base --is-ancestor \(c) \(t)": "",
        ])
        let installed = BuildStamp(version: "v1.2.0", commit: a)
        var offer = UpdateCheck.releaseOffer(release, remoteMain: t, installed: installed, exists: true, git: fakeGit(answers))
        XCTAssertEqual(offer.notes, ["Updates from the app", "One click."])
        XCTAssertEqual(offer.commits.map(\.subject), ["Update from the app", "Stamp the version"])
        XCTAssertEqual(offer.place, .fastForward)
        XCTAssertEqual(offer.blockers, [])

        answers["rev-parse --verify -q refs/tags/v1.3.0"] = a
        offer = UpdateCheck.releaseOffer(release, remoteMain: t, installed: installed, exists: true, git: fakeGit(answers))
        XCTAssertEqual(offer.notes, [], "a local tag that differs from GitHub's is not trusted")

        answers["merge-base --is-ancestor \(c) \(t)"] = nil
        offer = UpdateCheck.releaseOffer(release, remoteMain: t, installed: installed, exists: true, git: fakeGit(answers))
        XCTAssertEqual(offer.blockers, ["v1.3.0 is not on GitHub's main, so Keyling does not install it."])
    }

    func testReleaseInDirtyCheckoutBuildsInAWorktree() {
        let release = RemoteRelease(name: "v1.3.0", object: c, commit: c)
        let answers = checkout(status: " M Sources/x.swift", main: a, extra: [
            "cat-file -e \(c)^{commit}": "", "merge-base --is-ancestor \(a) \(c)": "", "merge-base --is-ancestor \(c) \(c)": "",
        ])
        let offer = UpdateCheck.releaseOffer(release, remoteMain: c, installed: BuildStamp(), exists: true, git: fakeGit(answers))
        XCTAssertEqual(offer.place, .worktree)
        XCTAssertEqual(offer.blockers, [])
    }

    func testCommitSubjectsAreCleanedAndCapped() {
        let lines = (0..<40).map { "\(String(format: "%040x", $0))\u{1f}line \($0)\u{202e}evil" }.joined(separator: "\n")
        let git = fakeGit(["cat-file -e \(a)^{commit}": "", "log --format=%H%x1f%s \(a)..\(b)": lines])
        let result = UpdateCheck.commits(from: a, to: b, git: git)
        XCTAssertEqual(result.list.count, UpdateCheck.listCap)
        XCTAssertEqual(result.more, 10)
        XCTAssertFalse(result.list[0].subject.unicodeScalars.contains("\u{202e}"))
        XCTAssertEqual(UpdateCheck.commits(from: nil, to: b, git: git).list, [])
    }

    // MARK: Network calls

    func testNetworkArgumentsPinRemoteProtocolAndSsh() {
        let ls = UpdateCheck.lsRemoteArguments()
        XCTAssertTrue(ls.contains(UpdateCheck.remote))
        XCTAssertTrue(ls.contains("protocol.allow=never"))
        let fetch = UpdateCheck.fetchArguments(source: "/src", release: "v1.3.0")
        XCTAssertEqual(Array(fetch.prefix(2)), ["-C", "/src"])
        XCTAssertTrue(fetch.contains("core.hooksPath=/dev/null"))
        XCTAssertTrue(fetch.contains("+refs/tags/v1.3.0:refs/tags/v1.3.0"))
        XCTAssertTrue(fetch.contains(UpdateCheck.remote))
        let env = UpdateCheck.environment(home: "/Users/me", agentSocket: nil)
        XCTAssertEqual(env["GIT_SSH_COMMAND"], "/usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=15")
        XCTAssertEqual(env["GIT_TERMINAL_PROMPT"], "0")
    }

    // MARK: Progress and result

    func testProgressFollowsStagesAndSwiftCounts() {
        var p = UpdateProgress()
        p.feed("::stage building")
        XCTAssertEqual(p.stage, .building)
        p.feed("[1/4] Compiling devlogin Updater.swift")
        XCTAssertEqual(p.fraction, 0.05 + 0.75 / 4, accuracy: 0.001)
        p.feed("[4/4] Linking keyling")
        XCTAssertEqual(p.fraction, 0.8, accuracy: 0.001)
        p.feed("::progress 0.85")
        p.feed("::stage signing")
        XCTAssertEqual(p.stage, .signing)
        XCTAssertEqual(p.fraction, 0.85, accuracy: 0.001, "never goes back")
        p.feed("::stage building")
        XCTAssertEqual(p.stage, .signing, "stages only move forward")
        p.feed("::failed Signing failed (wrong password, or the prompt was cancelled)")
        p.feed("  Full log: /Users/me/Library/Logs/Keyling/update.log")
        XCTAssertEqual(p.failure, "Signing failed (wrong password, or the prompt was cancelled)")
        XCTAssertEqual(p.logPath, "/Users/me/Library/Logs/Keyling/update.log")
        XCTAssertFalse(p.log.contains { $0.hasPrefix("::") })
        p.feed("::ready")
        XCTAssertTrue(p.ready)
        XCTAssertTrue(UpdateStage.building.cancellable)
        XCTAssertFalse(UpdateStage.installing.cancellable)
    }

    func testSwapResult() {
        let ok = SwapResult(text: "status=ok\ncommit=\(a)\nsummary=\nlog=/l\n")
        XCTAssertEqual(ok, SwapResult(ok: true, commit: a, summary: nil, log: "/l"))
        let failed = SwapResult(text: "status=failed\ncommit=\(a)\nsummary=Keyling did not quit, so nothing was installed.\nlog=/l")
        XCTAssertEqual(failed?.ok, false)
        XCTAssertEqual(failed?.summary, "Keyling did not quit, so nothing was installed.")
        XCTAssertNil(SwapResult(text: "garbage"))
    }

    func testCommandRunsBuildShUpdateThroughALoginShell() {
        let argv = UpdateCommand.arguments(buildDir: "/w", pid: 42, target: a, source: "/src")
        XCTAssertEqual(Array(argv.prefix(3)), ["/bin/zsh", "-l", "-i"])
        XCTAssertEqual(Array(argv.suffix(8)), ["/w/build.sh", "update", "--pid", "42", "--expect", a, "--source", "/src"])
    }

    // MARK: Menu

    func testMenuEntries() {
        let center = UpdateCenter(preview: nil, installed: BuildStamp())
        XCTAssertEqual(center.menuEntries, [UpdateCenter.MenuEntry(title: "Check for Updates…", checks: true)])
        center.offer = UpdateOffer(kind: .release(RemoteRelease(name: "v1.3.0", object: b, commit: c)), target: c)
        XCTAssertEqual(center.menuEntries.first, UpdateCenter.MenuEntry(title: "Update Keyling…", subtitle: "v1.3.0 is available", dot: true))
        XCTAssertEqual(center.menuEntries.count, 2)
    }

    // MARK: build.sh

    private var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    private func runBash(_ args: [String], env: [String: String] = [:]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = args
        p.environment = ["PATH": "/usr/bin:/bin"].merging(env) { $1 }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testBuildShSyntax() throws {
        XCTAssertEqual(try runBash(["-n", repo.appendingPathComponent("build.sh").path]).0, 0)
        XCTAssertEqual(try runBash(["-n", repo.appendingPathComponent("scripts/release.sh").path]).0, 0)
    }

    /// Run from a copy in an empty folder: should parsing ever let a call through, swift build
    /// finds no package there instead of building and signing Keyling.
    func testBuildShArguments() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyling-buildsh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("build.sh")
        try FileManager.default.copyItem(at: repo.appendingPathComponent("build.sh"), to: script)
        for bad in [["bogus"], ["install", "extra"], ["update"], ["update", "--pid", "12"], ["update", "--pid", "x", "--expect", a],
                    ["update", "--pid", "12", "--expect", "abc"], ["update", "--pid", "12", "--expect", a, "--source", "relative"],
                    ["update", "--pid", "12", "--expect", a, "--what"]] {
            let (code, out) = try runBash([script.path] + bad)
            XCTAssertEqual(code, 64, "\(bad): \(out)")
            XCTAssertTrue(out.hasPrefix("usage:"), out)
        }
        let dry = ["KEYLING_BUILD_ARGS_ONLY": "1"]
        XCTAssertEqual(try runBash([script.path, "update", "--pid", "12", "--expect", a, "--source", "/"], env: dry).1, "update 12 \(a) /\n")
        XCTAssertEqual(try runBash([script.path, "install"], env: dry).1, "install   \n")
        XCTAssertEqual(try runBash([script.path], env: dry).1, "build   \n")
    }
}
