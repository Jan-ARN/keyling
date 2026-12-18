import AppKit
import Darwin
import Foundation

/// One child process in its own process group, with stdin from /dev/null and stdout and stderr in
/// one pipe. Only the descriptors set up here reach it (POSIX_SPAWN_CLOEXEC_DEFAULT), so npm and
/// Gradle never inherit Keyling's sockets. The build ends when the process exits, not when the
/// pipe closes: a Gradle daemon or esbuild left behind may keep it open.
final class ReleaseProcess: @unchecked Sendable {
    /// A small, explicit environment: nothing of Keyling's own (no KEYLING_*/DEVLOGIN_*, no DYLD_*).
    static func environment(home: String, user: String, tmp: String) -> [String: String] {
        ["HOME": home, "USER": user, "LOGNAME": user, "SHELL": "/bin/zsh", "TMPDIR": tmp,
         "LANG": "en_US.UTF-8", "TERM": "dumb", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    }

    static var userName: String {
        guard let pw = getpwuid(getuid()), let name = pw.pointee.pw_name else { return "" }
        return String(cString: name)
    }

    private(set) var pid: pid_t = 0
    private let queue = DispatchQueue(label: "keyling.child-process.output")
    private var source: DispatchSourceRead?
    private var splitter = LineSplitter()
    private var readFD: Int32 = -1
    private var eof = false
    private var batch: [String] = []
    private var flushScheduled = false
    private let lock = NSLock()
    private var exitedFlag = false
    var exited: Bool { lock.withLock { exitedFlag } }

    /// Signals the child starts with at their default action: an ignored SIGTERM or SIGPIPE in
    /// Keyling would otherwise carry over, and the script's own trap on TERM would never run.
    private static let resetSignals: [Int32] = [SIGTERM, SIGINT, SIGHUP, SIGQUIT, SIGPIPE, SIGCHLD, SIGTSTP, SIGTTIN, SIGTTOU,
                                                SIGUSR1, SIGUSR2, SIGALRM]

    /// `onLines` gets raw lines in order on the main queue; `onExit` comes last, with the exit code
    /// (128 + signal when killed).
    func start(argv: [String], environment: [String: String], directory: String,
               onLines: @escaping ([String]) -> Void, onExit: @escaping (Int32) -> Void) throws {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { throw CLIError("could not make a pipe: \(String(cString: strerror(errno)))") }
        let (readEnd, writeEnd) = (fds[0], fds[1])
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
                                                    | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for s in Self.resetSignals { sigaddset(&defaults, s) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attributes, &mask)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, 1)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, 2)
        posix_spawn_file_actions_addchdir(&actions, directory)

        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }
        var child: pid_t = 0
        let status = posix_spawn(&child, argv[0], &actions, &attributes, cArgs, cEnv)
        close(writeEnd)
        guard status == 0 else {
            close(readEnd)
            throw CLIError("could not start \(argv[0]): \(String(cString: strerror(status)))")
        }
        pid = child
        readFD = readEnd
        _ = fcntl(readEnd, F_SETFL, fcntl(readEnd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: readEnd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.batch += self.drain()
            if self.eof { self.source?.cancel() }
            // At most ten updates a second: Gradle can print thousands of lines in a burst.
            guard !self.batch.isEmpty, !self.flushScheduled else { return }
            self.flushScheduled = true
            self.queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                self.flushScheduled = false
                let lines = self.batch
                self.batch = []
                if !lines.isEmpty { DispatchQueue.main.async { onLines(lines) } }
            }
        }
        source.setCancelHandler { close(readEnd) }
        self.source = source
        source.resume()

        Thread.detachNewThread { [self] in
            var raw: Int32 = 0
            while waitpid(child, &raw, 0) == -1 && errno == EINTR {}
            let code: Int32 = raw & 0x7f == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f)
            lock.withLock { exitedFlag = true }
            // A moment for what is still in the pipe, then stop reading even if a leftover holds it open.
            queue.asyncAfter(deadline: .now() + 0.4) { [self] in
                var lines = batch + (eof ? [] : drain())
                batch = []
                if let source = self.source, !source.isCancelled { source.cancel() }
                lines += splitter.flush()
                // Main queue, in order: the last lines arrive before the exit.
                DispatchQueue.main.async {
                    if !lines.isEmpty { onLines(lines) }
                    onExit(code)
                }
            }
        }
    }

    /// Reads what is there now. Runs on `queue` only, while the descriptor is open.
    private func drain() -> [String] {
        var lines: [String] = []
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(readFD, $0.baseAddress, $0.count) }
            if n > 0 {
                lines += buffer.withUnsafeBytes { splitter.feed(UnsafeRawBufferPointer(rebasing: $0.prefix(n))) }
            } else {
                if n == 0 { eof = true }
                return lines
            }
        }
    }

    /// SIGTERM to the whole group (so the child's own TERM trap runs), SIGKILL 3 s later if it is still there.
    func terminate(grace: TimeInterval = 3) {
        guard pid > 0, !exited else { return }
        let group = pid
        kill(-group, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
            if !exited { kill(-group, SIGKILL) }
        }
    }
}

// MARK: - Splitting output into lines

/// Bytes in, complete lines out. `\n`, `\r` and `\r\n` each end a line (npm and vite redraw a line
/// with `\r`). Each line is decoded on its own, so a character split across reads stays whole.
struct LineSplitter {
    private var pending: [UInt8] = []
    private var lastWasCR = false
    static let maxLine = 16 * 1024

    mutating func feed(_ bytes: UnsafeRawBufferPointer) -> [String] {
        var lines: [String] = []
        for b in bytes {
            if b == 0x0A, lastWasCR { lastWasCR = false; continue }
            lastWasCR = b == 0x0D
            if b == 0x0A || b == 0x0D {
                lines.append(String(decoding: pending, as: UTF8.self))
                pending.removeAll(keepingCapacity: true)
            } else if pending.count < Self.maxLine {
                pending.append(b)
            }
        }
        return lines
    }

    mutating func feed(_ data: Data) -> [String] { data.withUnsafeBytes { feed($0) } }

    mutating func flush() -> [String] {
        defer { pending.removeAll() }
        return pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)]
    }
}

enum ChildProcess {
    /// Keyling's own binary, symlinks resolved: the CLI runs through ~/.local/bin/keyling.
    static let ownExecutable: String =
        URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath().path

    /// Starts `argv` in its own session with stdin, stdout and stderr on /dev/null, and does not
    /// wait for it. `env` is the child's whole environment. Returns posix_spawn's status (0 = started).
    static func spawnDetached(_ argv: [String], env: [String], pid started: UnsafeMutablePointer<pid_t>? = nil) -> Int32 {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd in Int32(0)...2 { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0) }
        let cArgs = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup($0) } + [nil]
        defer { (cArgs + cEnv).forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, argv[0], &actions, &attributes, cArgs, cEnv)
        started?.pointee = pid
        return status
    }
}
