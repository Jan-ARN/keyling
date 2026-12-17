import Foundation
import XCTest
@testable import Keyling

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
            "KeylingBuiltAt": "2026-12-04T09:12:00Z", "KeylingSource": "/Users/me/src/keyling",
        ])
        XCTAssertEqual(stamp.version, "v1.3.0")
        XCTAssertEqual(stamp.short, "aaaaaaa")
        XCTAssertEqual(stamp.release, SemVer(1, 3, 0))
        XCTAssertNotNil(stamp.commitDate)
        XCTAssertNotNil(stamp.builtAt)
        let text = stamp.versionText(home: "/Users/me")
        XCTAssertTrue(text.hasPrefix("keyling v1.3.0\ncommit aaaaaaa on main, 2026-12-03"), text)
        XCTAssertTrue(text.hasSuffix("source ~/src/keyling"), text)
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
        XCTAssertEqual(UpdateCheck.mainBlockers(CheckoutFacts(exists: false), path: "~/src/keyling"),
                       ["Keyling's source folder ~/src/keyling is missing or is not a git checkout."])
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
        var offer = UpdateCheck.releaseOffer(release, remoteMain: t, installed: installed, exists: true, git: fakeGit(answers), signature: { _ in .valid })
        XCTAssertEqual(offer.notes, ["Updates from the app", "One click."])
        XCTAssertEqual(offer.commits.map(\.subject), ["Update from the app", "Stamp the version"])
        XCTAssertEqual(offer.place, .fastForward)
        XCTAssertEqual(offer.blockers, [])

        answers["rev-parse --verify -q refs/tags/v1.3.0"] = a
        offer = UpdateCheck.releaseOffer(release, remoteMain: t, installed: installed, exists: true, git: fakeGit(answers), signature: { _ in .valid })
        XCTAssertEqual(offer.notes, [], "a local tag that differs from GitHub's is not trusted")

        answers["merge-base --is-ancestor \(c) \(t)"] = nil
        offer = UpdateCheck.releaseOffer(release, remoteMain: t, installed: installed, exists: true, git: fakeGit(answers), signature: { _ in .valid })
        XCTAssertEqual(offer.blockers, ["v1.3.0 is not on GitHub's main, so Keyling does not install it."])
    }

    func testAReleaseWithoutJansSignatureIsNotOffered() {
        let release = RemoteRelease(name: "v1.3.0", object: b, commit: c)
        let git = fakeGit(checkout(main: a, extra: ["cat-file -e \(c)^{commit}": ""]))
        var asked: [RemoteRelease] = []
        for (signature, text) in [(TagSignature.unsigned, "Release v1.3.0 is not signed by you, so Keyling does not install it."),
                                  (.wrongKey, "Release v1.3.0 is not signed by you, so Keyling does not install it."),
                                  (.unreadable, "Could not read the signature of v1.3.0. Check again later.")] {
            let offer = UpdateCheck.releaseOffer(release, remoteMain: nil, installed: BuildStamp(), exists: true, git: git,
                                                 signature: { asked.append($0); return signature })
            XCTAssertEqual(offer.signature, signature)
            XCTAssertEqual(UpdateCheck.refusal(offer), text)
        }
        XCTAssertEqual(asked, [release, release, release])
        let missing = UpdateCheck.releaseOffer(release, remoteMain: nil, installed: BuildStamp(), exists: false, git: git, signature: { _ in .valid })
        XCTAssertEqual(missing.signature, .unreadable, "no checkout, no tag to check")
        XCTAssertNil(UpdateCheck.refusal(UpdateOffer(kind: .latestMain, target: a)))
    }

    func testReleaseInDirtyCheckoutBuildsInAWorktree() {
        let release = RemoteRelease(name: "v1.3.0", object: c, commit: c)
        let answers = checkout(status: " M Sources/x.swift", main: a, extra: [
            "cat-file -e \(c)^{commit}": "", "merge-base --is-ancestor \(a) \(c)": "", "merge-base --is-ancestor \(c) \(c)": "",
        ])
        let offer = UpdateCheck.releaseOffer(release, remoteMain: c, installed: BuildStamp(), exists: true, git: fakeGit(answers), signature: { _ in .valid })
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
        p.feed("[1/4] Compiling Keyling Updater.swift")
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

    func testPrebuiltRouteHasItsOwnStagesAndCancel() {
        XCTAssertEqual(UpdateStage.route(prebuilt: false), [.downloading, .building, .signing, .installing, .restarting])
        XCTAssertEqual(UpdateStage.route(prebuilt: true), [.downloading, .verifying, .signing, .installing, .restarting])
        var p = UpdateProgress()
        p.prebuilt = true
        XCTAssertTrue(p.cancellable, "a download can be stopped")
        p.downloaded(0.5)
        XCTAssertEqual(p.fraction, 0.275, accuracy: 0.001)
        p.feed("::stage verifying")
        XCTAssertEqual(p.stage, .verifying)
        XCTAssertEqual(p.fraction, 0.55, accuracy: 0.001)
        XCTAssertFalse(p.cancellable)
        p.feed("::stage verifying")
        p.feed("::stage signing")
        XCTAssertEqual(p.fraction, 0.65, accuracy: 0.001)
        XCTAssertTrue(p.cancellable)
        p.feed("::stage installing")
        XCTAssertFalse(p.cancellable)
        XCTAssertFalse(UpdateStage.downloading.cancellable, "the local route's fetch is not cancellable, as before")
    }

    // MARK: The CI build

    private func asset(_ id: Int, _ name: String, size: Int = 10, state: String? = "uploaded") -> ReleaseAsset {
        ReleaseAsset(id: id, name: name, size: size, state: state)
    }

    func testAssetSelection() {
        let zip = asset(1, "Keyling-v1.3.0.zip", size: 9_000_000), sum = asset(2, "Keyling-v1.3.0.zip.sha256", size: 85)
        let sig = asset(3, "Keyling-v1.3.0.zip.sig", size: 300)
        XCTAssertEqual(try Prebuilt.select([sig, asset(9, "notes.txt"), asset(10, "Keyling-v1.3.0.dmg"), sum, zip], tag: "v1.3.0").get(),
                       PrebuiltAssets(zip: zip, checksum: sum, signature: sig))
        func reason(_ assets: [ReleaseAsset]) -> String? {
            if case .failure(let r) = Prebuilt.select(assets, tag: "v1.3.0") { return r.reason }
            return nil
        }
        XCTAssertEqual(reason([]), "The release on GitHub has no ready-made build.")
        XCTAssertEqual(reason([zip]), "The release on GitHub has no ready-made build.")
        XCTAssertEqual(reason([zip, sum]), "The ready-made build is not signed by you yet.")
        XCTAssertEqual(reason([asset(1, "Keyling-v1.2.0.zip"), sum, sig]), "The release on GitHub has no ready-made build.", "another release's zip")
        XCTAssertEqual(reason([asset(1, "Keyling-v1.3.0.zip", state: "starter"), sum, sig]), "The release on GitHub has no ready-made build.",
                       "an upload that never finished")
        XCTAssertEqual(reason([asset(1, "Keyling-v1.3.0.zip", size: 400 * 1024 * 1024), sum, sig]), "The ready-made build has an odd size.")
        XCTAssertEqual(reason([zip, sum, asset(3, "Keyling-v1.3.0.zip.sig", size: 1 << 20)]), "The release's checksum or signature file is too large.")

        let json = #"{"tag_name":"v1.3.0","draft":false,"assets":[{"id":1,"name":"Keyling-v1.3.0.zip","size":9000000,"state":"uploaded","url":"x"},"#
            + #"{"id":2,"name":"Keyling-v1.3.0.zip.sha256","size":85,"state":"uploaded"},{"id":3,"name":"Keyling-v1.3.0.zip.sig","size":300,"state":"uploaded"}]}"#
        XCTAssertEqual(try Prebuilt.parseAssets(Data(json.utf8), tag: "v1.3.0").get().zip.id, 1)
        if case .success = Prebuilt.parseAssets(Data(json.utf8), tag: "v1.4.0") { XCTFail("another tag's release") }
        if case .success = Prebuilt.parseAssets(Data("<html>".utf8), tag: "v1.3.0") { XCTFail("not JSON") }
        XCTAssertEqual(Prebuilt.assetURL(zip).absoluteString, "https://api.github.com/repos/\(BuildIdentity.releaseRepo)/releases/assets/1")
        XCTAssertEqual(Prebuilt.releaseURL(tag: "v1.3.0")?.absoluteString, "https://api.github.com/repos/\(BuildIdentity.releaseRepo)/releases/tags/v1.3.0")
        XCTAssertNil(Prebuilt.releaseURL(tag: "v1.3.0/../../x"))
    }

    func testChecksumFile() {
        let sum = String(repeating: "ab", count: 32)
        XCTAssertEqual(Prebuilt.parseChecksum("\(sum)  Keyling-v1.3.0.zip\n", tag: "v1.3.0"), sum)
        XCTAssertEqual(Prebuilt.parseChecksum("\(sum) *Keyling-v1.3.0.zip", tag: "v1.3.0"), sum)
        XCTAssertNil(Prebuilt.parseChecksum("\(sum)  Keyling-v1.2.0.zip", tag: "v1.3.0"))
        XCTAssertNil(Prebuilt.parseChecksum("\(sum.uppercased())  Keyling-v1.3.0.zip", tag: "v1.3.0"))
        XCTAssertNil(Prebuilt.parseChecksum("\(sum)  Keyling-v1.3.0.zip\n\(sum)  other.zip", tag: "v1.3.0"))
        XCTAssertNil(Prebuilt.parseChecksum("", tag: "v1.3.0"))
    }

    func testRedirectsOnlyToGitHubDownloadHosts() {
        for ok in ["https://objects.githubusercontent.com/github-production-release-asset/1?sig=x",
                   "https://release-assets.githubusercontent.com/a/b"] {
            XCTAssertTrue(Prebuilt.redirectAllowed(URL(string: ok)), ok)
        }
        for bad in ["http://objects.githubusercontent.com/x", "https://objects.githubusercontent.com.evil.example/x",
                    "https://evil.example/x", "https://objects.githubusercontent.com:8443/x", "https://user@objects.githubusercontent.com/x",
                    "https://api.github.com/x"] {
            XCTAssertFalse(Prebuilt.redirectAllowed(URL(string: bad)), bad)
        }
        XCTAssertFalse(Prebuilt.redirectAllowed(nil))
        XCTAssertEqual(Prebuilt.httpReason(404, tag: "v1.3.0"), "GitHub has no ready-made build of v1.3.0, or the gh token can't see \(BuildIdentity.releaseRepo).")
        XCTAssertEqual(Prebuilt.httpReason(401, tag: "v1.3.0"), "GitHub refused the download (HTTP 401). The gh token may not reach \(BuildIdentity.releaseRepo).")
        XCTAssertEqual(Prebuilt.httpReason(302, tag: "v1.3.0"), "GitHub sent the download somewhere Keyling does not trust.")
    }

    private func info(commit: String, id: String = BuildIdentity.bundleID, version: String = "v1.3.0", dirty: Bool = false) -> [String: Any] {
        ["CFBundleIdentifier": id, "KeylingCommit": commit, "KeylingVersion": version, "KeylingDirty": dirty]
    }

    func testBundleMustBeKeylingAtTheSignedCommit() {
        let r = RemoteRelease(name: "v1.3.0", object: b, commit: c)
        XCTAssertNil(Prebuilt.checkBundle(info(commit: c), release: r))
        XCTAssertEqual(Prebuilt.checkBundle(info(commit: a), release: r)?.reason, "The download was built from another commit than v1.3.0.")
        XCTAssertEqual(Prebuilt.checkBundle(info(commit: c, id: "com.example.other"), release: r)?.reason, "The download is not Keyling.")
        XCTAssertEqual(Prebuilt.checkBundle(info(commit: c, version: "dev ccccccc"), release: r)?.reason, "The download is not stamped as v1.3.0.")
        XCTAssertEqual(Prebuilt.checkBundle(info(commit: c, dirty: true), release: r)?.reason, "The download is not stamped as v1.3.0.")
        XCTAssertEqual(Prebuilt.checkBundle(nil, release: r)?.reason, "The download has no Keyling.app in it.")
    }

    private func makeApp(in folder: URL, info: [String: Any], extra: String? = nil) throws -> URL {
        let app = folder.appendingPathComponent("Keyling.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: app.appendingPathComponent("Contents/MacOS/keyling"))
        if let extra { try Data().write(to: folder.appendingPathComponent(extra)) }
        return app
    }

    private func zip(_ source: URL, to zip: URL, keepParent: Bool = true) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k"] + (keepParent ? ["--keepParent"] : []) + [source.path, zip.path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyling-prebuilt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testUnpackTakesOnlyASingleKeylingApp() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src")
        let app = try makeApp(in: src, info: info(commit: c))
        try zip(app, to: dir.appendingPathComponent("good.zip"))
        let unpacked = try Prebuilt.unpack(dir.appendingPathComponent("good.zip"), into: dir.appendingPathComponent("out1")).get()
        XCTAssertNil(Prebuilt.checkBundle(NSDictionary(contentsOf: unpacked.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                                          release: RemoteRelease(name: "v1.3.0", object: b, commit: c)))
        try Data().write(to: src.appendingPathComponent("extra"))
        try zip(src, to: dir.appendingPathComponent("two.zip"), keepParent: false)
        if case .success = Prebuilt.unpack(dir.appendingPathComponent("two.zip"), into: dir.appendingPathComponent("out2")) { XCTFail("a second entry") }
        try Data("not a zip".utf8).write(to: dir.appendingPathComponent("bad.zip"))
        if case .success = Prebuilt.unpack(dir.appendingPathComponent("bad.zip"), into: dir.appendingPathComponent("out3")) { XCTFail("garbage") }
        XCTAssertEqual(try Hex.sha256(ofFile: dir.appendingPathComponent("bad.zip")), "a3989126344744ef800dbc88bf7e744853f3f2eac75c9ab3301f4e845ef22078")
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
        let sum = String(repeating: "e", count: 64)
        let pre = UpdateCommand.prebuiltArguments(buildDir: "/w", pid: 42, target: a, source: "/src", zip: "/d/K.zip", sha256: sum)
        XCTAssertEqual(Array(pre.prefix(3)), ["/bin/zsh", "-l", "-i"])
        XCTAssertEqual(Array(pre.suffix(12)), ["/w/build.sh", "install-prebuilt", "--pid", "42", "--expect", a, "--source", "/src",
                                               "--zip", "/d/K.zip", "--sha256", sum])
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
        XCTAssertEqual(try runBash(["-n", repo.appendingPathComponent("scripts/dmg.sh").path]).0, 0)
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
                    ["update", "--pid", "12", "--expect", a, "--what"], ["bundle", "extra"], ["dmg", "extra"],
                    ["update", "--pid", "12", "--expect", a, "--zip", script.path, "--sha256", String(repeating: "e", count: 64)],
                    ["install-prebuilt", "--pid", "12", "--expect", a],
                    ["install-prebuilt", "--pid", "12", "--expect", a, "--zip", script.path],
                    ["install-prebuilt", "--pid", "12", "--expect", a, "--zip", script.path, "--sha256", "abc"],
                    ["install-prebuilt", "--pid", "12", "--expect", a, "--zip", "relative.zip", "--sha256", String(repeating: "e", count: 64)],
                    ["install-prebuilt", "--pid", "12", "--expect", a, "--zip", "/no/such.zip", "--sha256", String(repeating: "e", count: 64)],
                    ["install-prebuilt", "--pid", "x", "--expect", a, "--zip", script.path, "--sha256", String(repeating: "e", count: 64)]] {
            let (code, out) = try runBash([script.path] + bad)
            XCTAssertEqual(code, 64, "\(bad): \(out)")
            XCTAssertTrue(out.hasPrefix("usage:"), out)
        }
        let dry = ["KEYLING_BUILD_ARGS_ONLY": "1"]
        XCTAssertEqual(try runBash([script.path, "update", "--pid", "12", "--expect", a, "--source", "/"], env: dry).1, "update 12 \(a) /\n")
        XCTAssertEqual(try runBash([script.path, "install"], env: dry).1, "install   \n")
        XCTAssertEqual(try runBash([script.path], env: dry).1, "build   \n")
        XCTAssertEqual(try runBash([script.path, "bundle"], env: dry).1, "bundle   \n")
        XCTAssertEqual(try runBash([script.path, "dmg"], env: dry).1, "dmg   \n")
        let sum = String(repeating: "e", count: 64)
        XCTAssertEqual(try runBash([script.path, "install-prebuilt", "--pid", "12", "--expect", a, "--zip", script.path, "--sha256", sum, "--source", "/"],
                                   env: dry).1, "prebuilt 12 \(a) / \(script.path) \(sum)\n")
    }

    /// Refused before anything is signed: no identity, or one that isn't a Developer ID Application identity.
    func testDmgShRefusesAnyOtherIdentity() throws {
        let script = repo.appendingPathComponent("scripts/dmg.sh").path
        XCTAssertEqual(try runBash([script]).0, 64)
        XCTAssertEqual(try runBash([script, "--check-identity"], env: ["KEYLING_SIGN_IDENTITY": ""]).0, 64)
        let (code, out) = try runBash([script, "--check-identity"], env: ["KEYLING_SIGN_IDENTITY": String(repeating: "0", count: 40)])
        XCTAssertEqual(code, 64, out)
        XCTAssertTrue(out.contains("not a \"Developer ID Application"), out)
    }

    private func git(_ args: [String], in dir: URL) throws -> String {
        let (code, out) = try runBash(["-c", #"exec /usr/bin/git "$@""#, "git", "-C", dir.path] + args,
                                      env: ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "HOME": dir.path])
        XCTAssertEqual(code, 0, "git \(args): \(out)")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// install-prebuilt in a throwaway repo at a v1.3.0 tag, with HOME moved away: every refusal
    /// comes before codesign, so the signing keychain is never asked.
    func testBuildShInstallPrebuiltRefusesABadDownload() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let checkout = root.appendingPathComponent("checkout")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        for file in ["build.sh", "Info.plist"] {
            try FileManager.default.copyItem(at: repo.appendingPathComponent(file), to: checkout.appendingPathComponent(file))
        }
        _ = try git(["init", "-q"], in: checkout)
        _ = try git(["add", "build.sh", "Info.plist"], in: checkout)
        _ = try git(["-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "x"], in: checkout)
        _ = try git(["tag", "v1.3.0"], in: checkout)
        let head = try git(["rev-parse", "HEAD"], in: checkout)
        // Should a refusal ever stop firing, codesign fails here instead of signing with a real identity.
        let noIdentity = String(repeating: "0", count: 40)

        func attempt(_ info: [String: Any], sha: String? = nil, extra: String? = nil) throws -> String {
            let dir = root.appendingPathComponent(UUID().uuidString)
            let app = try makeApp(in: dir, info: info)
            let zipFile = dir.appendingPathComponent("Keyling-v1.3.0.zip")
            try zip(app, to: zipFile)
            let home = root.appendingPathComponent("home")
            let (code, out) = try runBash([checkout.appendingPathComponent("build.sh").path, "install-prebuilt", "--pid", "999999", "--expect", head,
                                           "--zip", zipFile.path, "--sha256", try sha ?? Hex.sha256(ofFile: zipFile), "--source", checkout.path],
                                          env: ["HOME": home.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
                                                "KEYLING_SIGN_KEYCHAIN": home.appendingPathComponent("none").path, "KEYLING_SIGN_IDENTITY": noIdentity])
            XCTAssertEqual(code, 1, out)
            XCTAssertFalse(out.contains("::stage signing"), out)
            XCTAssertTrue(out.contains("::stage verifying"), out)
            return out.split(separator: "\n").first { $0.hasPrefix("::failed ") }.map { String($0.dropFirst(9)) } ?? out
        }
        XCTAssertEqual(try attempt(info(commit: head), sha: String(repeating: "e", count: 64)), "The download does not match its checksum")
        XCTAssertEqual(try attempt(info(commit: a)), "The download was built from another commit")
        XCTAssertEqual(try attempt(info(commit: head, id: "com.example.other")), "The download is not Keyling")
        XCTAssertEqual(try attempt(info(commit: head, version: "v1.2.0")), "The download is not stamped as this release")
        XCTAssertEqual(try attempt(info(commit: head, dirty: true)), "The download was built from uncommitted changes")
        let wrongHead = try runBash([checkout.appendingPathComponent("build.sh").path, "install-prebuilt", "--pid", "999999", "--expect", a,
                                     "--zip", checkout.appendingPathComponent("build.sh").path, "--sha256", String(repeating: "e", count: 64)],
                                    env: ["HOME": root.appendingPathComponent("home").path, "GIT_CONFIG_GLOBAL": "/dev/null",
                                          "KEYLING_SIGN_IDENTITY": noIdentity])
        XCTAssertTrue(wrongHead.1.contains("::failed The checkout moved to another commit"), wrongHead.1)
    }
}

final class BuildIdentityTests: XCTestCase {
    /// build.sh signs with Info.plist's id and the updater checks downloads against BuildIdentity's.
    func testInfoPlistAndBuildIdentityAgree() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: repo.appendingPathComponent("Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        XCTAssertEqual(plist?["CFBundleIdentifier"] as? String, BuildIdentity.bundleID)
    }
}
