import Darwin
import Foundation

/// Fake wallets, browser logins and credentials in places only stealers and worms look. Reading
/// one moves its access time; Keyling polls that, finds the reader and pauses it.
///
/// APFS updates the access time like Linux's relatime: only when it is older than the modification
/// time. So every decoy is armed with an access time in 2001 and armed again after each trip.
/// Clones (`ditto`, `cp -c`, Finder's Duplicate) don't read the file and don't move it; for those
/// the process scan matches decoy paths in a command's arguments.
enum WatchDecoys {
    struct Decoy {
        /// Below the home folder.
        var path: String
        /// The app folder this decoy pretends to belong to. If it already exists the app is
        /// installed and the decoy is skipped, so a real app never reads a fake file.
        var app: String?
        var content: () -> String

        /// What a copy command names: the app folder, or the file itself.
        var lure: String { app ?? path }
    }

    struct Planted: Codable, Equatable {
        var path: String
        var inode: UInt64
        var sha256: String
        /// Folders created for this decoy, outermost first, removed again when they are empty.
        var createdFolders: [String]
        var app: String?

        var lure: String { app ?? path }
    }

    static let fileName = "watch-decoys.json"
    /// 2001-01-01. A read sets the access time to now, far past this.
    static let armedAccessTime = 978_307_200
    /// Spotlight and backup tools may read a new file once; trips this soon after planting only re-arm.
    static let settleSeconds: TimeInterval = 120

    static let catalog: [Decoy] = {
        let support = "Library/Application Support/"
        let chromiumProfile = support + "Vivaldi/Default/"
        return [
            Decoy(path: support + "Exodus/exodus.wallet/seed.seco", app: support + "Exodus") { randomText(.base64, 1400) },
            Decoy(path: support + "atomic/Local Storage/leveldb/000003.log", app: support + "atomic") { randomText(.base64, 900) },
            Decoy(path: ".electrum/wallets/default_wallet", app: ".electrum") {
                #"{"keystore": {"type": "bip32", "xprv": "xprv9s21ZrQH143K"# + randomText(.alphanumeric, 95) + #""}, "wallet_type": "standard"}"#
            },
            Decoy(path: chromiumProfile + "Login Data", app: support + "Vivaldi") { "SQLite format 3\n" + randomText(.base64, 2000) },
            Decoy(path: chromiumProfile + "Cookies", app: support + "Vivaldi") { "SQLite format 3\n" + randomText(.base64, 2000) },
            Decoy(path: chromiumProfile + "Local Extension Settings/nkbihfbeogaeaoehlefnkodbefgpgknn/000003.log", app: support + "Vivaldi") {
                #"{"vault":"{\"data\":\""# + randomText(.base64, 600) + #"\",\"iv\":\""# + randomText(.base64, 24) + #"\"}"}"#
            },
            Decoy(path: ".aws/credentials.old") {
                "[default]\naws_access_key_id = AKIA\(randomText(.upper, 16))\naws_secret_access_key = \(randomText(.alphanumeric, 40))\n"
            },
            Decoy(path: ".npmrc.bak") { "//registry.npmjs.org/:_authToken=npm_\(randomText(.alphanumeric, 36))\n" },
            Decoy(path: ".config/gh/hosts.yml.bak") {
                "github.com:\n    oauth_token: gho_\(randomText(.alphanumeric, 36))\n    git_protocol: https\n"
            },
            Decoy(path: ".kube/config.old") {
                "apiVersion: v1\nkind: Config\nusers:\n- name: admin\n  user:\n    token: \(randomText(.alphanumeric, 64))\n"
            },
            Decoy(path: ".ssh/id_ed25519.old") {
                "-----BEGIN OPENSSH PRIVATE KEY-----\n"
                    + (0..<5).map { _ in randomText(.base64, 70) }.joined(separator: "\n")
                    + "\n-----END OPENSSH PRIVATE KEY-----\n"
            },
            Decoy(path: ".passwords.txt") {
                "bank: \(randomText(.alphanumeric, 14))\nicloud: \(randomText(.alphanumeric, 16))\nwork vpn: \(randomText(.alphanumeric, 12))\n"
            },
        ]
    }()

    /// For trufflehog: the daily key scan must neither trip the decoys nor report their fake keys.
    static let keyScanExcludes = catalog.map { NSRegularExpression.escapedPattern(for: "/" + $0.path) + "$" }

    // MARK: Pure decisions

    /// The decoys to plant: no file there yet, and the app they pretend to belong to is absent.
    /// Decided before anything is created, so decoys that share an app folder don't block each other.
    static func plan(_ catalog: [Decoy], exists: (String) -> Bool) -> [Decoy] {
        catalog.filter { d in !exists(d.path) && !(d.app.map(exists) ?? false) }
    }

    /// A trip: the file is still ours and was read since it was armed.
    static func isTripped(_ planted: Planted, inode: UInt64, accessTime: Int) -> Bool {
        inode == planted.inode && accessTime > armedAccessTime
    }

    /// The decoy a command names, if any. Arguments are joined, so a `sh -c '…'` or an AppleScript
    /// source counts; `\ ` is read as a space.
    static func match(_ arguments: [String], planted: [Planted]) -> Planted? {
        let text = arguments.dropFirst().joined(separator: " ").replacingOccurrences(of: "\\ ", with: " ")
        return planted.first { text.contains("/" + $0.lure) }
    }

    /// Whom to pause for a read: the nearest program in the chain that Apple didn't sign (the
    /// stealer behind `osascript` or `cp`), else the reader itself. Nothing when Keyling did it, or
    /// when a person typed it in a terminal; and never Claude Code, a terminal or an app's own
    /// process, which the alert names instead.
    static func freezeTarget(reader: WatchProc, readerSigner: WatchSigner, chain: [(proc: WatchProc, signer: WatchSigner)],
                             home: String = Home.path) -> WatchProc? {
        if reader.isKeyling || chain.contains(where: { $0.proc.isKeyling }) { return nil }
        if WatchRules.isInteractive(chain.map(\.proc), home: home) { return nil }
        for (p, signer) in [(reader, readerSigner)] + chain {
            if p.isClaudeCode || WatchRules.isTerminal(p) || p.inAppBundle && signer != .unsigned && signer != .adhoc { break }
            if signer != .apple { return p }
        }
        if reader.isClaudeCode || WatchRules.isTerminal(reader) || WatchRules.shells.contains(reader.name) { return nil }
        return reader
    }

    // MARK: Files

    static func plant(home: String, catalog: [Decoy] = catalog) -> [Planted] {
        let fm = FileManager.default
        return plan(catalog) { fm.fileExists(atPath: home + "/" + $0) }.compactMap { decoy in
            let file = home + "/" + decoy.path
            var created: [String] = []
            var folder = (decoy.path as NSString).deletingLastPathComponent
            while !folder.isEmpty, !fm.fileExists(atPath: home + "/" + folder) {
                created.insert(folder, at: 0)
                folder = (folder as NSString).deletingLastPathComponent
            }
            for f in created {
                guard mkdir(home + "/" + f, 0o700) == 0 else { return nil }
            }
            let text = decoy.content()
            let data = Data(text.utf8)
            let fd = open(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return nil }
            let written = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            close(fd)
            var info = stat()
            guard written == data.count, lstat(file, &info) == 0, arm(file) else {
                unlink(file)
                return nil
            }
            return Planted(path: decoy.path, inode: UInt64(info.st_ino), sha256: Hex.sha256(text), createdFolders: created, app: decoy.app)
        }
    }

    @discardableResult
    static func arm(_ file: String) -> Bool {
        var times = [timespec(tv_sec: armedAccessTime, tv_nsec: 0), timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT))]
        return utimensat(AT_FDCWD, file, &times, AT_SYMLINK_NOFOLLOW) == 0
    }

    /// The decoys read since they were armed. Only `lstat`: Keyling never opens a decoy.
    static func tripped(_ planted: [Planted], home: String) -> [Planted] {
        planted.filter { p in
            var info = stat()
            guard lstat(home + "/" + p.path, &info) == 0 else { return false }
            return isTripped(p, inode: UInt64(info.st_ino), accessTime: info.st_atimespec.tv_sec)
        }
    }

    /// Deletes decoys that are still exactly what Keyling wrote, then the folders it created for
    /// them once they are empty. A changed or replaced file stays: it may be the user's now.
    static func remove(_ planted: [Planted], home: String) {
        for p in planted {
            let file = home + "/" + p.path
            var info = stat()
            guard lstat(file, &info) == 0, UInt64(info.st_ino) == p.inode,
                  (try? Hex.sha256(ofFile: URL(fileURLWithPath: file))) == p.sha256 else { continue }
            unlink(file)
        }
        for folder in planted.flatMap(\.createdFolders).sorted(by: { $0.count > $1.count }) {
            rmdir(home + "/" + folder)
        }
    }

    /// Decoys whose app was installed after planting: its folder now holds something Keyling
    /// didn't create. They must go before the app reads them.
    static func takenOver(_ planted: [Planted], home: String) -> [Planted] {
        let ours = Set(planted.flatMap { [$0.path] + $0.createdFolders })
        return planted.filter { p in
            guard let app = p.app else { return false }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: home + "/" + app)) ?? []
            return names.contains { !ours.contains(app + "/" + $0) }
        }
    }

    // MARK: Content

    enum Alphabet: String {
        case alphanumeric = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
        case upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
        case base64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    }

    /// Random per install, so a published list of Keyling's decoys can't name their contents.
    static func randomText(_ alphabet: Alphabet, _ count: Int) -> String {
        let letters = Array(alphabet.rawValue)
        return String((0..<count).map { _ in letters.randomElement()! })
    }
}
