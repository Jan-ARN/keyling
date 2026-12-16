import Darwin
import Foundation

/// The user's real home and temp folders, from the user database and the kernel rather than from
/// `HOME`, `CFFIXED_USER_HOME` or `TMPDIR`, which any caller can set. Every path Keyling trusts
/// (the login keychain, its support folder, logs, adb) is built from these.
enum Home {
    static let path: String = {
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16 * 1024)
        guard getpwuid_r(getuid(), &pwd, &buffer, buffer.count, &result) == 0, result != nil, let dir = pwd.pw_dir else {
            fatalError("no home folder for uid \(getuid())")
        }
        return String(cString: dir)
    }()

    static var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// The per-user temp folder (`/var/folders/…/T/`), as the kernel reports it.
    static let temporary: URL = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else {
            fatalError("no temp folder for uid \(getuid())")
        }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
    }()

    /// `~/Library/Caches`.
    static var caches: URL { url.appendingPathComponent("Library/Caches", isDirectory: true) }

    /// `path` with `home` shown as `~`, for display only.
    static func tilde(_ path: String, home: String = Home.path) -> String {
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
