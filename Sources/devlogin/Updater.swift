import AppKit
import Foundation
import SwiftUI

// MARK: - Versions

/// A release tag `vX.Y.Z`. Anything else (pre-releases, other tags) is not a release.
struct SemVer: Comparable, Codable, Hashable, CustomStringConvertible {
    var major: Int, minor: Int, patch: Int

    init(_ major: Int, _ minor: Int, _ patch: Int) { (self.major, self.minor, self.patch) = (major, minor, patch) }

    init?(tag: String) {
        guard let m = tag.wholeMatch(of: #/v(\d{1,6})\.(\d{1,6})\.(\d{1,6})/#),
              let a = Int(m.1), let b = Int(m.2), let c = Int(m.3) else { return nil }
        self.init(a, b, c)
    }

    static func < (l: SemVer, r: SemVer) -> Bool { (l.major, l.minor, l.patch) < (r.major, r.minor, r.patch) }
    var description: String { "v\(major).\(minor).\(patch)" }
}

/// What build.sh stamps into the app's Info.plist: the release or commit it was built from and where.
struct BuildStamp: Equatable {
    var bundleVersion: String?
    /// "v1.3.0" for a release build, "dev 3f2b157" otherwise.
    var version: String?
    /// For a dev build: the newest release it contains.
    var baseVersion: String?
    var commit: String?
    var commitDate: Date?
    var branch: String?
    var dirty = false
    var builtAt: Date?
    var source: String?

    /// Where a build without a source stamp (a CI bundle) assumes its checkout is.
    static var defaultSource: String { (CodeFolders.absolute().first ?? Home.path) + "/keyling" }

    init(version: String? = nil, baseVersion: String? = nil, commit: String? = nil, commitDate: Date? = nil, branch: String? = nil,
         dirty: Bool = false, builtAt: Date? = nil, source: String? = nil) {
        (self.version, self.baseVersion, self.commit, self.commitDate, self.branch, self.dirty, self.builtAt, self.source) =
            (version, baseVersion, commit, commitDate, branch, dirty, builtAt, source)
    }

    init(info: [String: Any]) {
        func text(_ key: String) -> String? { (info[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let iso = ISO8601DateFormatter()
        bundleVersion = Doctor.versionString(info)
        version = text("KeylingVersion")
        baseVersion = text("KeylingBaseVersion")
        commit = text("KeylingCommit").flatMap { $0.wholeMatch(of: #/[0-9a-f]{40}/#) != nil ? $0 : nil }
        commitDate = text("KeylingCommitDate").flatMap { iso.date(from: $0) }
        branch = text("KeylingBranch")
        dirty = info["KeylingDirty"] as? Bool ?? false
        builtAt = text("KeylingBuiltAt").flatMap { iso.date(from: $0) }
        source = text("KeylingSource")
    }

    var short: String? { commit.map { String($0.prefix(7)) } }
    var sourcePath: String { source ?? Self.defaultSource }
    /// The release this build is, or contains; nil for an unstamped build or one before any release.
    var release: SemVer? { version.flatMap(SemVer.init(tag:)) ?? baseVersion.flatMap(SemVer.init(tag:)) }

    /// `keyling --version`.
    func versionText(home: String = Home.path) -> String {
        guard let short else {
            return "keyling \(bundleVersion ?? "dev")\nno version stamp (built before stamping, or not by build.sh)"
        }
        var lines = ["keyling \(version ?? "dev \(short)")"]
        var commitLine = "commit \(short)"
        if let branch { commitLine += " on \(branch)" }
        if let commitDate { commitLine += ", \(Self.format(commitDate, "yyyy-MM-dd"))" }
        if dirty { commitLine += ", plus uncommitted changes" }
        lines.append(commitLine)
        if let baseVersion, version.flatMap(SemVer.init(tag:)) == nil { lines.append("based on \(baseVersion)") }
        if let builtAt { lines.append("built \(Self.format(builtAt, "yyyy-MM-dd HH:mm"))") }
        lines.append("source \(Home.tilde(sourcePath, home: home))")
        return lines.joined(separator: "\n")
    }

    /// "v1.2.0" or "dev 3f2b157", for the update window.
    var label: String { version ?? short.map { "dev \($0)" } ?? "an unstamped build" }

    static func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = pattern
        return f.string(from: date)
    }

    /// The installed app's stamp; the CLI runs through a symlink in ~/.local/bin, so resolve it.
    static var current: BuildStamp {
        let executable = URL(fileURLWithPath: ChildProcess.ownExecutable)
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents",
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")) as? [String: Any]
        else { return BuildStamp() }
        return BuildStamp(info: info)
    }
}

// MARK: - Releases on GitHub

/// A `vX.Y.Z` tag as GitHub lists it: the tag object and the commit it points at.
struct RemoteRelease: Codable, Equatable {
    var name: String
    var object: String
    var commit: String
    var version: SemVer { SemVer(tag: name) ?? SemVer(0, 0, 0) }
}

/// The last answer from GitHub. Kept across launches; a failed check leaves it as it was.
struct RemoteState: Codable, Equatable {
    var main: String?
    var releases: [RemoteRelease]
    var checkedAt: Date
}

struct IncomingCommit: Equatable, Identifiable {
    var id: String
    var subject: String
    var short: String { String(id.prefix(7)) }
}

enum BuildPlace: Equatable {
    /// The checkout is on main, clean, and already at the release.
    case checkout
    /// The checkout is on main, clean and strictly behind: move main forward first.
    case fastForward
    /// Anything else: a detached worktree under Keyling's support folder; the checkout stays as it is.
    case worktree
}

struct CheckoutFacts: Equatable {
    var exists = true
    var branch: String?
    var changedFiles = 0
    var main: String?
    /// The checkout's config names a filter command, which a checkout or merge would run.
    var hasFilter = false
}

/// The update the window offers: a release, or for the user the newest local main.
struct UpdateOffer: Equatable {
    enum Kind: Equatable {
        case release(RemoteRelease)
        case latestMain
    }

    var kind: Kind
    var target: String
    var place: BuildPlace = .worktree
    var notes: [String] = []
    var commits: [IncomingCommit] = []
    var more = 0
    var blockers: [String] = []
    /// For a release: whether its tag is signed by a key compiled into this app. Only `.valid` is offered.
    var signature: TagSignature = .valid

    var title: String {
        switch kind {
        case .release(let r): r.name
        case .latestMain: "main \(target.prefix(7))"
        }
    }

    var changeCount: Int { commits.count + more }
}

enum UpdateCheck {
    static let branch = "main"
    /// Compiled in: the repo's own config is writable by agents, so it can't say where releases come from.
    static let remote = "git@github.com:\(BuildIdentity.releaseRepo).git"
    static let listCap = 30

    /// One git read in the checkout: trimmed stdout, or nil when git failed.
    typealias Git = ([String]) -> String?

    // MARK: - Parsing GitHub's answer

    /// `git ls-remote <url> refs/heads/main refs/tags/v*`: annotated tags appear twice, the `^{}`
    /// line naming the commit.
    static func parseLsRemote(_ text: String) -> RemoteState {
        var main: String?
        var objects: [String: String] = [:], peeled: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0].wholeMatch(of: #/[0-9a-f]{40}/#) != nil else { continue }
            let (sha, ref) = (parts[0], parts[1])
            if ref == "refs/heads/\(branch)" { main = sha; continue }
            guard ref.hasPrefix("refs/tags/") else { continue }
            var name = String(ref.dropFirst("refs/tags/".count))
            if name.hasSuffix("^{}") {
                name.removeLast(3)
                if SemVer(tag: name) != nil { peeled[name] = sha }
            } else if SemVer(tag: name) != nil {
                objects[name] = sha
            }
        }
        let releases = objects.map { RemoteRelease(name: $0.key, object: $0.value, commit: peeled[$0.key] ?? $0.value) }
            .sorted { $0.version > $1.version }
        return RemoteState(main: main, releases: releases, checkedAt: Date())
    }

    /// The newest release above what is installed. Any release counts for an unstamped build.
    static func newest(_ state: RemoteState, installed: BuildStamp) -> RemoteRelease? {
        guard let top = state.releases.max(by: { $0.version < $1.version }) else { return nil }
        if let commit = installed.commit, commit == top.commit { return nil }
        guard let have = installed.release else { return top }
        return top.version > have ? top : nil
    }

    // MARK: - The checkout

    static func facts(exists: Bool, git: Git) -> CheckoutFacts {
        guard exists, git(["rev-parse", "--git-dir"]) != nil else { return CheckoutFacts(exists: false) }
        var f = CheckoutFacts()
        f.branch = git(["symbolic-ref", "--short", "-q", "HEAD"]).flatMap { $0.isEmpty ? nil : $0 }
        f.changedFiles = (git(["status", "--porcelain", "--untracked-files=all"]) ?? "").split(separator: "\n").count
        f.main = git(["rev-parse", "--verify", "-q", "refs/heads/\(branch)"])
        f.hasFilter = !(git(["config", "--local", "--includes", "--get-regexp", #"^filter\."#]) ?? "").isEmpty
        return f
    }

    /// Never pulls a diverged or ahead main, and never leaves the checkout detached.
    static func place(_ f: CheckoutFacts, target: String, mainIsAncestor: Bool) -> BuildPlace {
        guard f.branch == branch, f.changedFiles == 0, let main = f.main else { return .worktree }
        if main == target { return .checkout }
        return mainIsAncestor ? .fastForward : .worktree
    }

    /// Building local main happens in the checkout itself, so it has to be clean and on main.
    static func mainBlockers(_ f: CheckoutFacts, path: String) -> [String] {
        guard f.exists else { return ["Keyling's source folder \(path) is missing or is not a git checkout."] }
        var out: [String] = []
        if f.main == nil { out.append("\(path) has no \(branch) branch.") }
        if f.branch != branch {
            out.append(f.branch.map { "The checkout is on \($0), not \(branch). Switch to \(branch) to build it." }
                ?? "The checkout is not on a branch. Switch to \(branch) to build it.")
        }
        if f.changedFiles > 0 {
            out.append("The checkout has \(Plural.count(f.changedFiles, "uncommitted change")). Commit or stash \(f.changedFiles == 1 ? "it" : "them") first.")
        }
        if f.hasFilter { out.append("The checkout's git config sets a filter. Remove it first.") }
        return out
    }

    /// Release notes from the tag's message, without a signature block.
    static func notes(_ contents: String) -> [String] {
        var lines: [String] = []
        for raw in contents.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.hasPrefix("-----BEGIN ") { break }
            let line = PromptText.clean(String(raw), cap: 160)
            if !line.isEmpty { lines.append(line) }
        }
        return Array(lines.prefix(listCap))
    }

    static func parseLog(_ text: String) -> [IncomingCommit] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\u{1f}", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].wholeMatch(of: #/[0-9a-f]{40}/#) != nil else { return nil }
            return IncomingCommit(id: String(parts[0]), subject: PromptText.clean(String(parts[1]), cap: 120))
        }
    }

    static func commits(from installed: String?, to target: String, git: Git) -> (list: [IncomingCommit], more: Int) {
        guard let installed, installed != target, git(["cat-file", "-e", installed + "^{commit}"]) != nil else { return ([], 0) }
        let all = parseLog(git(["log", "--format=%H%x1f%s", "\(installed)..\(target)"]) ?? "")
        return (Array(all.prefix(listCap)), max(all.count - listCap, 0))
    }

    /// The offer for a release, from what is in the checkout now. The local tag must be the one
    /// GitHub listed, and the commit must be on GitHub's main.
    static func releaseOffer(_ r: RemoteRelease, remoteMain: String?, installed: BuildStamp, exists: Bool, git: Git,
                             signature: (RemoteRelease) -> TagSignature) -> UpdateOffer {
        var o = UpdateOffer(kind: .release(r), target: r.commit, signature: .unreadable)
        let f = facts(exists: exists, git: git)
        guard f.exists else {
            o.blockers = mainBlockers(f, path: Home.tilde(installed.sourcePath, home: Home.path))
            return o
        }
        o.signature = signature(r)
        let local = git(["rev-parse", "--verify", "-q", "refs/tags/\(r.name)"])
        let localCommit = git(["rev-parse", "--verify", "-q", "refs/tags/\(r.name)^{commit}"])
        if local == r.object, localCommit == r.commit {
            o.notes = notes(git(["tag", "-l", "--format=%(contents)", r.name]) ?? "")
        }
        if git(["cat-file", "-e", r.commit + "^{commit}"]) != nil {
            (o.commits, o.more) = commits(from: installed.commit, to: r.commit, git: git)
            let behind = f.main.map { git(["merge-base", "--is-ancestor", $0, r.commit]) != nil } ?? false
            o.place = place(f, target: r.commit, mainIsAncestor: behind)
            if let remoteMain, git(["merge-base", "--is-ancestor", r.commit, remoteMain]) == nil {
                o.blockers.append("\(r.name) is not on GitHub's \(branch), so Keyling does not install it.")
            }
        }
        if f.hasFilter { o.blockers.append("The checkout's git config sets a filter. Remove it, then update again.") }
        return o
    }

    /// The tag object GitHub listed, byte for byte as git stores it (its hash is what ls-remote named).
    static func tagObject(source: String, object: String) -> String? {
        guard object.wholeMatch(of: #/[0-9a-f]{40}/#) != nil, let r = SafeGit.run(SafeGit.tool, source, ["cat-file", "tag", object]),
              r.status == 0 else { return nil }
        return r.output
    }

    static func checkSignature(source: String) -> (RemoteRelease) -> TagSignature {
        // A lightweight tag names the commit itself and carries no signature.
        { $0.object == $0.commit ? .unsigned : ReleaseSigning.verifyTag(tagObject(source: source, object: $0.object), release: $0) }
    }

    /// What the window says about a newer release that is not offered.
    static func refusal(_ o: UpdateOffer) -> String? {
        switch o.signature {
        case .valid: nil
        case .unsigned, .wrongKey: "Release \(o.title) is not signed by you, so Keyling does not install it."
        case .unreadable: "Could not read the signature of \(o.title). Check again later."
        }
    }

    /// The user's own way to build unreleased work: local main, in the checkout.
    static func latestMainOffer(installed: BuildStamp, exists: Bool, git: Git) -> UpdateOffer? {
        let f = facts(exists: exists, git: git)
        guard let main = f.main, main != installed.commit else { return nil }
        // After a release built in a worktree, local main can be older than what is installed.
        if let installed = installed.commit, git(["merge-base", "--is-ancestor", main, installed]) != nil { return nil }
        var o = UpdateOffer(kind: .latestMain, target: main, place: .checkout)
        (o.commits, o.more) = commits(from: installed.commit, to: main, git: git)
        o.blockers = mainBlockers(f, path: Home.tilde(installed.sourcePath, home: Home.path))
        return o
    }

    // MARK: - Network

    /// Git may reach GitHub over ssh only.
    static let protocols = ["-c", "protocol.allow=never", "-c", "protocol.ssh.allow=always"]

    static func environment(home: String, agentSocket: String?) -> [String: String] {
        // GIT_NO_REPLACE_OBJECTS: a `refs/replace/` ref could show another tree under the signed SHA.
        var env = ["PATH": "/usr/bin:/bin", "HOME": home, "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_NOSYSTEM": "1", "GIT_NO_REPLACE_OBJECTS": "1",
                   "GIT_SSH_COMMAND": "/usr/bin/ssh -o BatchMode=yes -o ConnectTimeout=15", "LANG": "en_US.UTF-8"]
        if let agentSocket { env["SSH_AUTH_SOCK"] = agentSocket }
        return env
    }

    /// Run from `/`, not the checkout, so the checkout's config can't redirect it.
    static func lsRemoteArguments() -> [String] {
        protocols + ["ls-remote", remote, "refs/heads/\(branch)", "refs/tags/v*"]
    }

    static func fetchArguments(source: String, release: String?) -> [String] {
        ["-C", source] + SafeGit.off + protocols + ["-c", "credential.helper=", "fetch", "--quiet", "--no-tags", "--no-recurse-submodules",
                                                    remote, "+refs/heads/\(branch):refs/remotes/origin/\(branch)"]
            + (release.map { ["+refs/tags/\($0):refs/tags/\($0)"] } ?? [])
    }

    /// nil when the call failed or timed out: the caller keeps what it knew.
    static func network(_ args: [String], timeout: TimeInterval = 45) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: SafeGit.tool)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        p.environment = environment(home: Home.path, agentSocket: ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"])
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { if p.isRunning { p.terminate() } }
        timer.resume()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

// MARK: - Running build.sh

enum UpdateStage: Int, CaseIterable, Comparable {
    case downloading, verifying, building, signing, installing, restarting

    static func < (a: UpdateStage, b: UpdateStage) -> Bool { a.rawValue < b.rawValue }

    /// The stages one update goes through: the CI build is downloaded and checked, a local one is built.
    static func route(prebuilt: Bool) -> [UpdateStage] {
        prebuilt ? [.downloading, .verifying, .signing, .installing, .restarting] : [.downloading, .building, .signing, .installing, .restarting]
    }

    var title: String {
        switch self {
        case .downloading: "Downloading changes"
        case .verifying: "Checking the download"
        case .building: "Building"
        case .signing: "Signing"
        case .installing: "Installing"
        case .restarting: "Restarting"
        }
    }

    init?(marker: String) {
        switch marker {
        case "downloading": self = .downloading
        case "verifying": self = .verifying
        case "building": self = .building
        case "signing": self = .signing
        case "installing": self = .installing
        case "restarting": self = .restarting
        default: return nil
        }
    }

    /// The share of the bar each stage fills: building, or downloading the CI build, takes most of the time.
    func range(prebuilt: Bool) -> ClosedRange<Double> {
        switch (self, prebuilt) {
        case (.downloading, false): 0...0.05
        case (.downloading, true): 0...0.55
        case (.verifying, _): 0.55...0.65
        case (.building, _): 0.05...0.8
        case (.signing, false): 0.8...0.9
        case (.signing, true): 0.65...0.9
        case (.installing, _): 0.9...0.97
        case (.restarting, _): 0.97...1
        }
    }

    var range: ClosedRange<Double> { range(prebuilt: false) }

    /// Cancel stops before anything outside the checkout changes.
    func cancellable(prebuilt: Bool) -> Bool {
        self == .signing || (prebuilt ? self == .downloading : self == .building)
    }

    var cancellable: Bool { cancellable(prebuilt: false) }
}

/// build.sh's output, read line by line: `::stage`, `::progress`, swift's `[n/m]`, `::failed`, `::ready`.
struct UpdateProgress: Equatable {
    var stage: UpdateStage = .downloading
    /// Installing the CI build of a release instead of building it here.
    var prebuilt = false
    var fraction = 0.0
    var failure: String?
    var logPath: String?
    var ready = false
    /// Everything but the markers, for "Show details".
    var log: [String] = []

    static let logCap = 2000

    mutating func feed(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("::") {
            let parts = line.dropFirst(2).split(separator: " ", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            switch parts.first {
            case "stage":
                if let s = UpdateStage(marker: value), s >= stage {
                    stage = s
                    advance(to: s.range(prebuilt: prebuilt).lowerBound)
                }
            case "progress": if let f = Double(value) { advance(to: f) }
            case "failed": failure = PromptText.clean(value, cap: 160)
            case "ready": ready = true
            default: break
            }
            return
        }
        log.append(raw)
        if log.count > Self.logCap { log.removeFirst(log.count - Self.logCap) }
        if line.hasPrefix("Full log: ") { logPath = String(line.dropFirst("Full log: ".count)) }
        if stage == .building, let m = line.firstMatch(of: #/^\[(\d+)/(\d+)\]/#), let n = Double(m.1), let total = Double(m.2), total > 0 {
            let r = UpdateStage.building.range
            advance(to: r.lowerBound + (r.upperBound - r.lowerBound) * min(n / total, 1))
        }
    }

    var cancellable: Bool { stage.cancellable(prebuilt: prebuilt) }

    /// Download progress (0...1) within the downloading stage of the CI build.
    mutating func downloaded(_ share: Double) {
        let r = UpdateStage.downloading.range(prebuilt: prebuilt)
        advance(to: r.lowerBound + (r.upperBound - r.lowerBound) * min(max(share, 0), 1))
    }

    private mutating func advance(to value: Double) { fraction = min(max(fraction, value), 1) }
}

/// The swap step's note for the relaunched app (build.sh `write_result`).
struct SwapResult: Equatable {
    var ok: Bool
    var commit: String?
    var summary: String?
    var log: String?

    static var file: String { Home.path + "/Library/Logs/Keyling/update-result" }

    init(ok: Bool, commit: String? = nil, summary: String? = nil, log: String? = nil) {
        (self.ok, self.commit, self.summary, self.log) = (ok, commit, summary, log)
    }

    init?(text: String) {
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            fields[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        guard let status = fields["status"], status == "ok" || status == "failed" else { return nil }
        ok = status == "ok"
        commit = fields["commit"].flatMap { $0.isEmpty ? nil : $0 }
        summary = fields["summary"].flatMap { $0.isEmpty ? nil : PromptText.clean($0, cap: 160) }
        log = fields["log"].flatMap { $0.isEmpty ? nil : $0 }
    }
}

enum UpdateCommand {
    /// Through a login, interactive zsh, as in a terminal, so swift and codesign come from the user's PATH.
    static func arguments(buildDir: String, pid: Int32, target: String, source: String) -> [String] {
        ["/bin/zsh", "-l", "-i", "-c", #"exec "$@""#, "zsh", buildDir + "/build.sh", "update", "--pid", String(pid), "--expect", target,
         "--source", source]
    }

    /// build.sh at the release's own commit checks the zip again, signs and installs the CI build.
    static func prebuiltArguments(buildDir: String, pid: Int32, target: String, source: String, zip: String, sha256: String) -> [String] {
        ["/bin/zsh", "-l", "-i", "-c", #"exec "$@""#, "zsh", buildDir + "/build.sh", "install-prebuilt", "--pid", String(pid), "--expect", target,
         "--source", source, "--zip", zip, "--sha256", sha256]
    }

    static var worktree: String { Support.path("update-build") }
    static var download: URL { URL(fileURLWithPath: Support.path("update-download"), isDirectory: true) }
}

/// The one Touch ID an update asks for. When the release may be downloaded, it is the prompt that
/// opens Keyling's gh token, in this process only: the agent's unlock window is not opened or extended.
enum UpdateToken {
    static let secretID = "gh"

    static func confirm(_ what: String, download: Bool) throws -> String? {
        guard download, let record = try? Secrets.load(secretID), let policy = try? record.decodedPolicy(),
              policy.profile == ProxyProfile.github.name || SecretOps.isGh(policy.binary)
        else {
            try TouchID.confirm(what)
            return nil
        }
        if policy.tierValue == .c {
            try TouchID.confirm(what)
            return try? Secrets.open(record, reason: what)
        }
        do {
            return try Secrets.open(record, reason: what + " (downloads it from GitHub with your gh token)")
        } catch let error as CLIError where error.description.contains("locked for good") {
            // A fingerprint change makes the token unusable; the update still works by building.
            try TouchID.confirm(what)
            return nil
        }
    }
}

/// Downloads and checks the CI build of a signed release. Runs on the updater's queue.
enum PrebuiltFetch {
    static func run(_ r: RemoteRelease, fetch: GitHubFetch, folder: URL, progress: @escaping (Double) -> Void,
                    verifying: () -> Void) -> Result<(zip: URL, sha256: String), PrebuiltRefusal> {
        defer { fetch.close() }
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return .failure(PrebuiltRefusal(reason: "Could not make a folder for the download."))
        }
        func get(_ url: URL, _ accept: String, _ file: URL, _ max: Int, _ onProgress: ((Double) -> Void)? = nil) -> PrebuiltRefusal? {
            do {
                try fetch.get(url, accept: accept, to: file, maxBytes: max, progress: onProgress)
                return nil
            } catch GitHubFetch.Failure.status(let status) {
                return PrebuiltRefusal(reason: Prebuilt.httpReason(status, tag: r.name))
            } catch GitHubFetch.Failure.tooLarge {
                return PrebuiltRefusal(reason: "The download from GitHub is larger than expected.")
            } catch GitHubFetch.Failure.cancelled {
                return PrebuiltRefusal(reason: "Update cancelled. Nothing changed.")
            } catch {
                return PrebuiltRefusal(reason: "Could not reach GitHub to download \(r.name).")
            }
        }
        guard let releaseURL = Prebuilt.releaseURL(tag: r.name) else { return .failure(PrebuiltRefusal(reason: "\(r.name) is not a release name.")) }
        let json = folder.appendingPathComponent("release.json")
        if let refusal = get(releaseURL, "application/vnd.github+json", json, 1 << 20) { return .failure(refusal) }
        let assets: PrebuiltAssets
        switch Prebuilt.parseAssets((try? Data(contentsOf: json)) ?? Data(), tag: r.name) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let a): assets = a
        }
        let checksumFile = folder.appendingPathComponent(assets.checksum.name)
        let signatureFile = folder.appendingPathComponent(assets.signature.name)
        let zip = folder.appendingPathComponent(assets.zip.name)
        let octet = "application/octet-stream"
        for (asset, file) in [(assets.checksum, checksumFile), (assets.signature, signatureFile)] {
            if let refusal = get(Prebuilt.assetURL(asset), octet, file, Prebuilt.maxSmallBytes) { return .failure(refusal) }
        }
        if let refusal = get(Prebuilt.assetURL(assets.zip), octet, zip, Prebuilt.maxZipBytes, progress) { return .failure(refusal) }
        verifying()
        guard (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) == assets.zip.size, let sha = try? Hex.sha256(ofFile: zip) else {
            return .failure(PrebuiltRefusal(reason: "The download is incomplete."))
        }
        let text = { (url: URL) in (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        if let refusal = Prebuilt.verify(zipSHA256: sha, checksumText: text(checksumFile), signatureText: text(signatureFile), release: r) {
            return .failure(refusal)
        }
        let unpacked = folder.appendingPathComponent("check")
        switch Prebuilt.unpack(zip, into: unpacked) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let app):
            let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
            if let refusal = Prebuilt.checkBundle(info, release: r) { return .failure(refusal) }
        }
        try? fm.removeItem(at: unpacked)
        return .success((zip, sha))
    }
}

// MARK: - The app's updater

/// Watches GitHub for new releases and installs one when the user clicks "Update and Restart". Only the
/// app UI starts an update; there is no CLI, socket or URL way in.
final class UpdateCenter: NSObject, ObservableObject {
    static let shared = UpdateCenter()
    static let autoCheckKey = "updateCheckAutomatically"
    static let remoteKey = "updateRemoteState"
    static let checkInterval: TimeInterval = 6 * 3600

    enum Activity: Equatable {
        case idle
        case checking
        case running(UpdateProgress)
        case failed(summary: String, progress: UpdateProgress?)
        /// The CI build could not be used; the release can still be built on this Mac.
        case fallback(reason: String, offer: UpdateOffer)
    }

    @Published var offer: UpdateOffer?
    @Published var latestMain: UpdateOffer?
    @Published var activity: Activity = .idle
    @Published var notice: String?
    /// A newer release whose tag is not signed by the user's key: said in the window, never offered.
    @Published var refusal: String?
    @Published var installed = BuildStamp.current
    @Published var lastChecked: Date?
    @Published var autoCheck: Bool {
        didSet { UserDefaults.standard.set(autoCheck, forKey: Self.autoCheckKey) }
    }

    private var remote: RemoteState?
    private var timer: Timer?
    private var process: ReleaseProcess?
    private var download: GitHubFetch?
    private var cancelling = false
    private var window: NSWindow?
    private let queue = DispatchQueue(label: "keyling.updater")

    override init() {
        autoCheck = UserDefaults.standard.object(forKey: Self.autoCheckKey) as? Bool ?? true
        super.init()
    }

    #if DEBUG
    convenience init(preview offer: UpdateOffer?, installed: BuildStamp, activity: Activity = .idle, latestMain: UpdateOffer? = nil,
                     refusal: String? = nil) {
        self.init()
        self.offer = offer
        self.refusal = refusal
        self.installed = installed
        self.activity = activity
        self.latestMain = latestMain
        lastChecked = Date()
    }
    #endif

    func start() {
        readSwapResult()
        remote = (UserDefaults.standard.data(forKey: Self.remoteKey)).flatMap { try? JSONDecoder().decode(RemoteState.self, from: $0) }
        lastChecked = remote?.checkedAt
        refreshLocal()
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            guard let self, self.autoCheck else { return }
            self.check()
        }
        if autoCheck { check() }
    }

    var isRunning: Bool {
        if case .running = activity { return true }
        return false
    }

    /// Asks GitHub for its release tags; fetches a newer one so its notes can be read. A failure is
    /// silent and keeps the last known state.
    func check() {
        guard !isRunning, activity != .checking else { return }
        switch activity {
        case .failed, .fallback: break
        default: activity = .checking
        }
        let installed = self.installed
        queue.async { [weak self] in
            var state: RemoteState?
            if let text = UpdateCheck.network(UpdateCheck.lsRemoteArguments()) {
                state = UpdateCheck.parseLsRemote(text)
                if let s = state, let newest = UpdateCheck.newest(s, installed: installed),
                   SafeGit.output(SafeGit.tool, installed.sourcePath, ["rev-parse", "--verify", "-q", "refs/tags/\(newest.name)"]) != newest.object {
                    _ = UpdateCheck.network(UpdateCheck.fetchArguments(source: installed.sourcePath, release: newest.name), timeout: 120)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if let state {
                    self.remote = state
                    self.lastChecked = state.checkedAt
                    if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: Self.remoteKey) }
                }
                if self.activity == .checking { self.activity = .idle }
                self.refreshLocal()
            }
        }
    }

    /// Re-reads the checkout against the last known releases. No network.
    func refreshLocal() {
        let installed = self.installed, remote = self.remote
        queue.async { [weak self] in
            let (offer, main, refusal) = Self.evaluate(installed: installed, remote: remote)
            DispatchQueue.main.async {
                self?.offer = offer
                self?.latestMain = main
                self?.refusal = refusal
            }
        }
    }

    private static func evaluate(installed: BuildStamp, remote: RemoteState?) -> (UpdateOffer?, UpdateOffer?, String?) {
        let source = installed.sourcePath
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: source, isDirectory: &isDir) && isDir.boolValue
        let git: UpdateCheck.Git = { SafeGit.output(SafeGit.tool, source, $0) }
        let release = remote.flatMap { r in UpdateCheck.newest(r, installed: installed).map { (r, $0) } }
        let checked = release.map {
            UpdateCheck.releaseOffer($0.1, remoteMain: $0.0.main, installed: installed, exists: exists, git: git,
                                     signature: UpdateCheck.checkSignature(source: source))
        }
        let offer = checked?.signature == .valid ? checked : nil
        return (offer, UpdateCheck.latestMainOffer(installed: installed, exists: exists, git: git), checked.flatMap(UpdateCheck.refusal))
    }

    // MARK: Updating

    /// Touch ID, then fetch and check the release (or local main), pick where to build, run build.sh.
    /// A release is installed from its CI build when it has a signed one, else built here.
    func install(_ shown: UpdateOffer, prebuilt: Bool = true) {
        guard !isRunning, shown.blockers.isEmpty else { return }
        notice = nil
        activity = .running(UpdateProgress())
        let installed = self.installed, remote = self.remote
        queue.async { [weak self] in
            var buildDir = installed.sourcePath
            var token: String?
            let failure: String? = {
                do {
                    let what = shown.kind == .latestMain ? "build and install Keyling from main \(shown.target.prefix(7))"
                                                          : "install Keyling \(shown.title)"
                    token = try UpdateToken.confirm(what, download: prebuilt && shown.kind != .latestMain)
                } catch {
                    return "Touch ID was not confirmed, so nothing changed."
                }
                let source = installed.sourcePath
                let git: UpdateCheck.Git = { SafeGit.output(SafeGit.tool, source, $0) }
                var offer = shown
                if case .release(let r) = shown.kind {
                    guard UpdateCheck.network(UpdateCheck.fetchArguments(source: source, release: r.name), timeout: 180) != nil else {
                        return "Could not download \(r.name) from GitHub. Nothing changed."
                    }
                    offer = UpdateCheck.releaseOffer(r, remoteMain: remote?.main, installed: installed, exists: true, git: git,
                                                     signature: UpdateCheck.checkSignature(source: source))
                    guard git(["rev-parse", "--verify", "-q", "refs/tags/\(r.name)^{commit}"]) == r.commit else {
                        return "The downloaded \(r.name) is not the one GitHub listed. Nothing changed."
                    }
                    if let refusal = UpdateCheck.refusal(offer) { return refusal }
                } else if let fresh = UpdateCheck.latestMainOffer(installed: installed, exists: true, git: git) {
                    offer = fresh
                }
                if let blocker = offer.blockers.first { return blocker }
                guard offer.target == shown.target else { return "The checkout changed since the list was shown. Look again, then update." }
                switch offer.place {
                case .checkout: break
                case .fastForward:
                    guard let r = SafeGit.run(SafeGit.tool, source, ["merge", "--ff-only", "--quiet", offer.target], writes: true), r.status == 0
                    else { return "Could not move main forward to \(offer.title). Nothing changed." }
                case .worktree:
                    let dir = UpdateCommand.worktree
                    Self.removeWorktree(source: source)
                    guard let r = SafeGit.run(SafeGit.tool, source, ["worktree", "add", "--detach", "--quiet", dir, offer.target], writes: true),
                          r.status == 0 else { return "Could not check out \(offer.title) for building. Nothing changed." }
                    buildDir = dir
                }
                guard SafeGit.output(SafeGit.tool, buildDir, ["rev-parse", "HEAD"]) == offer.target else {
                    return "The build folder is not at \(offer.title). Nothing changed."
                }
                return nil
            }()
            DispatchQueue.main.async {
                guard let self else { return }
                if let failure {
                    Self.cleanUp(source: installed.sourcePath)
                    self.activity = .failed(summary: failure, progress: nil)
                } else if case .release(let r) = shown.kind, let token {
                    self.installPrebuilt(r, offer: shown, buildDir: buildDir, source: installed.sourcePath, token: token)
                } else {
                    self.runBuild(buildDir: buildDir, source: installed.sourcePath, target: shown.target)
                }
            }
        }
    }

    private static func removeWorktree(source: String) {
        guard FileManager.default.fileExists(atPath: UpdateCommand.worktree) else { return }
        _ = SafeGit.run(SafeGit.tool, source, ["worktree", "remove", "--force", UpdateCommand.worktree], writes: true)
        // git knows a worktree by its full path, so after the support folder's rename it no longer
        // recognises this one: then it is only a leftover build folder.
        try? FileManager.default.removeItem(atPath: UpdateCommand.worktree)
        _ = SafeGit.run(SafeGit.tool, source, ["worktree", "prune"], writes: true)
    }

    private static func cleanUp(source: String) {
        DispatchQueue.global(qos: .utility).async { removeWorktree(source: source) }
    }

    private func installPrebuilt(_ r: RemoteRelease, offer: UpdateOffer, buildDir: String, source: String, token: String) {
        var progress = UpdateProgress()
        progress.prebuilt = true
        activity = .running(progress)
        cancelling = false
        let fetch = GitHubFetch(token: token)
        download = fetch
        let folder = UpdateCommand.download
        let update: (@escaping (inout UpdateProgress) -> Void) -> Void = { [weak self] change in
            DispatchQueue.main.async {
                guard let self, case .running(var p) = self.activity else { return }
                change(&p)
                self.activity = .running(p)
            }
        }
        queue.async { [weak self] in
            let outcome = PrebuiltFetch.run(r, fetch: fetch, folder: folder, progress: { share in update { $0.downloaded(share) } },
                                            verifying: { update { $0.feed("::stage verifying") } })
            DispatchQueue.main.async {
                guard let self else { return }
                self.download = nil
                switch outcome {
                case .success where self.cancelling:
                    Self.cleanUp(source: source)
                    self.activity = .idle
                    self.notice = "Update cancelled. Nothing changed."
                case .success(let file):
                    self.run(UpdateCommand.prebuiltArguments(buildDir: buildDir, pid: getpid(), target: r.commit, source: source,
                                                             zip: file.zip.path, sha256: file.sha256),
                             buildDir: buildDir, source: source)
                case .failure(let refusal):
                    Self.cleanUp(source: source)
                    if self.cancelling {
                        self.activity = .idle
                        self.notice = "Update cancelled. Nothing changed."
                    } else {
                        self.activity = .fallback(reason: refusal.reason, offer: offer)
                    }
                }
            }
        }
    }

    private func runBuild(buildDir: String, source: String, target: String) {
        var progress = UpdateProgress()
        progress.stage = .building
        progress.fraction = UpdateStage.building.range.lowerBound
        activity = .running(progress)
        cancelling = false
        run(UpdateCommand.arguments(buildDir: buildDir, pid: getpid(), target: target, source: source), buildDir: buildDir, source: source)
    }

    private func run(_ argv: [String], buildDir: String, source: String) {
        let process = ReleaseProcess()
        self.process = process
        let env = ReleaseProcess.environment(home: Home.path, user: ReleaseProcess.userName, tmp: Home.temporary.path)
        do {
            try process.start(argv: argv, environment: env, directory: buildDir,
                              onLines: { [weak self] lines in
                                  guard let self, case .running(var p) = self.activity else { return }
                                  for line in lines { p.feed(line) }
                                  self.activity = .running(p)
                              },
                              onExit: { [weak self] code in self?.finished(code: code, source: source) })
        } catch {
            Self.cleanUp(source: source)
            activity = .failed(summary: "Could not start the build: \(error)", progress: nil)
        }
    }

    private func finished(code: Int32, source: String) {
        process = nil
        guard case .running(var p) = activity else { return }
        if code == 0, p.ready {
            p.stage = .restarting
            p.fraction = 1
            activity = .running(p)
            queue.async {
                Self.removeWorktree(source: source)
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            // The swap step gives up after 60 s if Keyling is still running; say so instead of "Restarting" forever.
            DispatchQueue.main.asyncAfter(deadline: .now() + 70) { [weak self] in
                guard let self, case .running = self.activity else { return }
                self.activity = .failed(summary: "Keyling could not quit, so nothing was installed.", progress: p)
            }
            return
        }
        Self.cleanUp(source: source)
        if cancelling {
            activity = .idle
            notice = "Update cancelled. Nothing changed."
            return
        }
        activity = .failed(summary: p.failure ?? "The update stopped (exit code \(code)).", progress: p)
    }

    func cancel() {
        guard case .running(let p) = activity, p.cancellable else { return }
        if let download {
            cancelling = true
            download.cancel()
        } else if let process {
            cancelling = true
            process.terminate()
        }
    }

    func dismissFailure() {
        switch activity {
        case .failed, .fallback: activity = .idle
        default: break
        }
    }

    private func readSwapResult() {
        guard let text = try? String(contentsOfFile: SwapResult.file, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: SwapResult.file)
        guard let result = SwapResult(text: text) else { return }
        if result.ok {
            notice = "Updated to \(installed.label)."
            return
        }
        var p = UpdateProgress()
        p.logPath = result.log
        activity = .failed(summary: result.summary ?? "The update did not finish. The old Keyling stays.", progress: p)
        showWindow()
    }

    // MARK: Window and menu

    func showWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: UpdateView.width, height: 420),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Update Keyling"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: UpdateView(center: self))
            w.contentView = host
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
    }

    struct MenuEntry: Equatable {
        var title: String
        var subtitle: String?
        var dot = false
        var checks = false
    }

    var menuEntries: [MenuEntry] {
        var entries: [MenuEntry] = []
        if isRunning {
            entries.append(MenuEntry(title: "Updating Keyling…"))
        } else if let offer {
            entries.append(MenuEntry(title: "Update Keyling…", subtitle: "\(offer.title) is available", dot: true))
        }
        entries.append(MenuEntry(title: "Check for Updates…", checks: true))
        return entries
    }

    func addMenuItems(to menu: NSMenu) {
        for entry in menuEntries {
            let item = NSMenuItem(title: entry.title, action: entry.checks ? #selector(checkFromMenu) : #selector(openFromMenu), keyEquivalent: "")
            item.target = self
            item.subtitle = entry.subtitle
            if entry.dot { item.image = Self.dot }
            menu.addItem(item)
        }
    }

    static var dot: NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.midX - 4, y: rect.midY - 4, width: 8, height: 8)).fill()
            return true
        }
        image.accessibilityDescription = "Update available"
        return image
    }

    @objc private func openFromMenu() { showWindow() }

    @objc private func checkFromMenu() {
        showWindow()
        check()
    }
}
