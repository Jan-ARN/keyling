import Darwin
import Foundation

/// The files the user marked "watch" in `keyling protect`: an alert when one changes or a program
/// that isn't theirs opens it. Opens are seen the way decoys are: the access time is set to 2001,
/// APFS moves it on a read, and a poll notices. Keyling only uses `lstat`, never opens the file.
enum WatchProtected {
    struct Seen: Codable, Equatable {
        var inode: UInt64
        var size: Int64
        var modified: Int
        var accessed: Int
    }

    enum Change: Equatable { case changed, removed, opened }

    static func seen(_ path: String) -> Seen? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Seen(inode: UInt64(info.st_ino), size: Int64(info.st_size), modified: info.st_mtimespec.tv_sec,
                    accessed: info.st_atimespec.tv_sec)
    }

    /// A folder's access time moves on every listing, so only files are watched for opens.
    static func isFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    static func compare(_ before: Seen?, _ now: Seen?) -> Change? {
        guard let before else { return nil }
        guard let now else { return .removed }
        if now.inode != before.inode || now.size != before.size || now.modified != before.modified { return .changed }
        return now.accessed > WatchDecoys.armedAccessTime && before.accessed <= WatchDecoys.armedAccessTime ? .opened : nil
    }

    /// Programs that open files for the user or for the system: Finder and Quick Look, Spotlight,
    /// backups, and editors. Their opens say nothing.
    static let usersOwnOpeners: Set<String> = [
        "Finder", "QuickLookUIService", "qlmanage", "mds", "mds_stores", "mdworker", "mdworker_shared", "backupd", "backupd-helper",
        "TextEdit", "Xcode", "Code", "Code Helper", "Cursor", "Cursor Helper", "Zed", "nvim", "vim", "vi", "nano", "emacs",
        "BBEdit", "Sublime Text", "Nova", "fileproviderd", "bird", "cloudd", "Keyling", "keyling",
    ]

    static func title(_ change: Change, path: String, home: String, by program: String?) -> String {
        let shown = Home.tilde(path, home: home)
        switch change {
        case .changed: return "\(shown) changed" + (program.map { " (\($0) has it open)" } ?? "")
        case .removed: return "\(shown) was deleted or moved"
        case .opened: return (program ?? "A program") + " opened \(shown)"
        }
    }
}
