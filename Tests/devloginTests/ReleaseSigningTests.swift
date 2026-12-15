import Foundation
import XCTest
@testable import devlogin

/// Release tags and CI downloads signed with a throwaway key made in a temp folder.
final class ReleaseSigningTests: XCTestCase {
    private let commit = String(repeating: "c", count: 40)
    private let sha = String(repeating: "5", count: 64)
    private var dir: URL!
    private var key: URL { dir.appendingPathComponent("key") }
    private var signers: String = ""

    private var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("keyling-sign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "throwaway", "-f", key.path])
        let pub = try String(contentsOf: dir.appendingPathComponent("key.pub"), encoding: .utf8)
            .split(separator: " ").prefix(2).joined(separator: " ")
        signers = "jan namespaces=\"git,keyling-release\" \(pub)\n"
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    private func run(_ tool: String, _ args: [String], in cwd: URL? = nil, env: [String: String] = [:]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": dir.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"].merging(env) { $1 }
        if let cwd { p.currentDirectoryURL = cwd }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CLIError("\(tool) \(args) failed") }
        return String(decoding: data, as: UTF8.self)
    }

    private func sign(_ text: String, namespace: String) throws -> String {
        let file = dir.appendingPathComponent("msg-\(UUID().uuidString)")
        try Data(text.utf8).write(to: file)
        try run("/usr/bin/ssh-keygen", ["-q", "-Y", "sign", "-f", key.path, "-n", namespace, file.path])
        return try String(contentsOf: URL(fileURLWithPath: file.path + ".sig"), encoding: .utf8)
    }

    private func tagPayload(name: String = "v1.3.0", object: String? = nil) -> String {
        "object \(object ?? commit)\ntype commit\ntag \(name)\ntagger the user <x@users.noreply.github.com> 1764800000 +0100\n\nWhat's new\n"
    }

    // MARK: The key

    func testCompiledKeyIsTheRepoFile() throws {
        let file = try String(contentsOf: repo.appendingPathComponent("release-signers"), encoding: .utf8)
        XCTAssertEqual(file, ReleaseSigners.allowedSigners)
        XCTAssertEqual(ReleaseSigners.keys.count, 1)
        XCTAssertTrue(ReleaseSigners.keys[0].hasPrefix("ssh-ed25519 "))
    }

    // MARK: Tags

    func testTagSignedWithTheKeyIsValid() throws {
        let release = RemoteRelease(name: "v1.3.0", object: String(repeating: "b", count: 40), commit: commit)
        let payload = tagPayload()
        let tag = payload + (try sign(payload, namespace: "git"))
        XCTAssertEqual(ReleaseSigning.verifyTag(tag, release: release, signers: signers), .valid)
        XCTAssertEqual(ReleaseSigning.verifyTag(tag, release: release), .wrongKey, "the throwaway key is not the user's")
        XCTAssertEqual(ReleaseSigning.verifyTag(payload, release: release, signers: signers), .unsigned)
        XCTAssertEqual(ReleaseSigning.verifyTag(nil, release: release, signers: signers), .unreadable)
        XCTAssertEqual(ReleaseSigning.verifyTag(tag.replacingOccurrences(of: "What's new", with: "What's NEW"), release: release, signers: signers),
                       .wrongKey, "a changed message breaks the signature")
        let other = RemoteRelease(name: "v1.3.0", object: release.object, commit: String(repeating: "d", count: 40))
        XCTAssertEqual(ReleaseSigning.verifyTag(tag, release: other, signers: signers), .wrongKey, "the tag must name the commit GitHub listed")
        let renamed = RemoteRelease(name: "v9.0.0", object: release.object, commit: commit)
        XCTAssertEqual(ReleaseSigning.verifyTag(tag, release: renamed, signers: signers), .wrongKey, "a signed v1.3.0 is not a v9.0.0")
        let wrongNamespace = payload + (try sign(payload, namespace: "keyling-release"))
        XCTAssertEqual(ReleaseSigning.verifyTag(wrongNamespace, release: release, signers: signers), .wrongKey)
        XCTAssertEqual(ReleaseSigning.verifyTag(payload + "-----BEGIN PGP SIGNATURE-----\nx\n", release: release, signers: signers), .wrongKey)
    }

    /// The same check on a tag git itself signed, as `scripts/release.sh` makes it.
    func testTagMadeByGitTagSIsValid() throws {
        let work = dir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let git = "/usr/bin/git"
        let id = ["-c", "user.name=the user", "-c", "user.email=x@users.noreply.github.com", "-c", "commit.gpgsign=false"]
        try run(git, ["init", "-q"], in: work)
        try run(git, id + ["commit", "-q", "--allow-empty", "-m", "first"], in: work)
        try run(git, id + ["-c", "gpg.format=ssh", "-c", "user.signingkey=\(key.path)", "-c", "gpg.ssh.program=/usr/bin/ssh-keygen",
                           "tag", "-s", "-m", "Updates from the app", "v1.3.0"], in: work)
        let head = try run(git, ["rev-parse", "HEAD"], in: work).trimmingCharacters(in: .whitespacesAndNewlines)
        let object = try run(git, ["rev-parse", "refs/tags/v1.3.0"], in: work).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = try run(git, ["cat-file", "tag", object], in: work)
        let release = RemoteRelease(name: "v1.3.0", object: object, commit: head)
        XCTAssertEqual(ReleaseSigning.verifyTag(text, release: release, signers: signers), .valid)
        XCTAssertEqual(ReleaseSigning.verifyTag(text, release: release), .wrongKey)
    }

    // MARK: CI downloads

    func testReleaseShSignsTheMessageTheAppChecks() throws {
        let script = try String(contentsOf: repo.appendingPathComponent("scripts/release.sh"), encoding: .utf8)
        XCTAssertTrue(script.contains(#"printf 'keyling-release %s %s %s\n' "$TAG" "$commit" "$sha""#))
        XCTAssertEqual(ReleaseSigning.downloadMessage(tag: "v1.3.0", commit: commit, sha256: sha), "keyling-release v1.3.0 \(commit) \(sha)\n")
        XCTAssertTrue(script.contains("-Y sign -n \(ReleaseSigners.downloadNamespace)"))
        XCTAssertTrue(script.contains("git tag -s "), "release tags are signed")
    }

    func testDownloadSignatureBindsTagCommitAndChecksum() throws {
        let sig = try sign(ReleaseSigning.downloadMessage(tag: "v1.3.0", commit: commit, sha256: sha), namespace: "keyling-release")
        XCTAssertTrue(ReleaseSigning.verifyDownload(signature: sig, tag: "v1.3.0", commit: commit, sha256: sha, signers: signers))
        XCTAssertFalse(ReleaseSigning.verifyDownload(signature: sig, tag: "v1.3.0", commit: commit, sha256: sha), "only the user's key")
        XCTAssertFalse(ReleaseSigning.verifyDownload(signature: sig, tag: "v1.3.0", commit: commit, sha256: String(repeating: "6", count: 64), signers: signers))
        XCTAssertFalse(ReleaseSigning.verifyDownload(signature: sig, tag: "v1.4.0", commit: commit, sha256: sha, signers: signers))
        XCTAssertFalse(ReleaseSigning.verifyDownload(signature: sig, tag: "v1.3.0", commit: String(repeating: "d", count: 40), sha256: sha, signers: signers))
        let gitNamespace = try sign(ReleaseSigning.downloadMessage(tag: "v1.3.0", commit: commit, sha256: sha), namespace: "git")
        XCTAssertFalse(ReleaseSigning.verifyDownload(signature: gitNamespace, tag: "v1.3.0", commit: commit, sha256: sha, signers: signers),
                       "a tag signature can't stand in for a download signature")
        XCTAssertFalse(ReleaseSigning.verifyDownload(signature: "", tag: "v1.3.0", commit: commit, sha256: sha, signers: signers))
    }

    func testPrebuiltVerifyOrder() throws {
        let release = RemoteRelease(name: "v1.3.0", object: commit, commit: commit)
        let sig = try sign(ReleaseSigning.downloadMessage(tag: "v1.3.0", commit: commit, sha256: sha), namespace: "keyling-release")
        let checksum = "\(sha)  Keyling-v1.3.0.zip\n"
        XCTAssertNil(Prebuilt.verify(zipSHA256: sha, checksumText: checksum, signatureText: sig, release: release, signers: signers))
        XCTAssertEqual(Prebuilt.verify(zipSHA256: String(repeating: "6", count: 64), checksumText: checksum, signatureText: sig, release: release,
                                       signers: signers)?.reason, "The download does not match its checksum.")
        XCTAssertEqual(Prebuilt.verify(zipSHA256: sha, checksumText: checksum, signatureText: sig, release: release)?.reason,
                       "The ready-made build is not signed by you.")
        let moved = RemoteRelease(name: "v1.3.0", object: commit, commit: String(repeating: "d", count: 40))
        XCTAssertEqual(Prebuilt.verify(zipSHA256: sha, checksumText: checksum, signatureText: sig, release: moved, signers: signers)?.reason,
                       "The ready-made build is not signed by you.", "the signature names the commit it was made for")
    }

    // MARK: Workflows

    /// No YAML parser without installing one, so the rules that matter are read line by line.
    func testWorkflowsPinEveryActionAndNeverRunPullRequestTarget() throws {
        let folder = repo.appendingPathComponent(".github/workflows")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".yml") }.sorted()
        XCTAssertEqual(files, ["ci.yml", "release.yml"])
        for name in files {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            XCTAssertFalse(text.contains("pull_request_target"), name)
            XCTAssertFalse(text.contains("\t"), "\(name): YAML does not allow tabs")
            XCTAssertTrue(text.contains("\npermissions:"), "\(name): top-level permissions")
            var usesCount = 0
            var inRun = false, runIndent = 0
            for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
                let indent = line.prefix { $0 == " " }.count
                let body = line.trimmingCharacters(in: .whitespaces)
                if inRun, !body.isEmpty, indent <= runIndent { inRun = false }
                if inRun {
                    XCTAssertFalse(body.contains("${{"), "\(name): expressions go through env, not into a script: \(body)")
                }
                if let m = body.firstMatch(of: #/^(?:- )?run:\s*(.*)$/#) {
                    inRun = String(m.1).hasPrefix("|") || String(m.1).hasPrefix(">")
                    runIndent = indent
                    XCTAssertFalse(String(m.1).contains("${{"), "\(name): \(body)")
                }
                if let m = body.firstMatch(of: #/^(?:- )?uses:\s*(\S+)(.*)$/#) {
                    usesCount += 1
                    let ref = String(m.1)
                    XCTAssertNotNil(ref.wholeMatch(of: #/[A-Za-z0-9_.-]+/[A-Za-z0-9_.\/-]+@[0-9a-f]{40}/#), "\(name): \(ref) is not pinned to a commit")
                    XCTAssertNotNil(String(m.2).firstMatch(of: #/#\s*v\d+/#), "\(name): \(ref) has no version comment")
                    XCTAssertTrue(ref.hasPrefix("actions/checkout@"), "\(name): only actions/checkout is used")
                }
            }
            XCTAssertGreaterThan(usesCount, 0, name)
        }
        let release = try String(contentsOf: folder.appendingPathComponent("release.yml"), encoding: .utf8)
        XCTAssertTrue(release.contains("contents: write"))
        XCTAssertTrue(release.contains("tag -v"), "release.yml checks the tag signature before building")
        XCTAssertFalse(release.contains("codesign"), "CI never signs")
        let ci = try String(contentsOf: folder.appendingPathComponent("ci.yml"), encoding: .utf8)
        XCTAssertFalse(ci.contains("contents: write"))
    }
}
