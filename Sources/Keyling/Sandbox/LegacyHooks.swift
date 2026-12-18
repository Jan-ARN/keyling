import Foundation

/// What older Claude Code settings still name after the shell sandbox was removed. They keep
/// working until `keyling setup claude` takes them out, so an update never breaks every Bash call.
enum LegacyHooks {
    /// Was `CLAUDE_CODE_SHELL_PREFIX`: now runs the command as is.
    static let shellName = "keyling-shell"
    /// Was the PostToolUse hook that explained sandbox refusals: now says nothing.
    static let sandboxHintCommand = "sandbox-hint"
    /// Where `keyling sandbox off` set the prefix aside.
    static let parkedPrefixKey = "KEYLING_SHELL_PREFIX_OFF"

    static func runShell(_ args: [String]) -> Int32 {
        guard args.count == 1 else {
            FileHandle.standardError.write(Data("keyling-shell: expected one shell string, got \(args.count) arguments\n".utf8))
            return 64
        }
        let argv = ["/bin/zsh", "-c", args[0]]
        let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        execv(argv[0], cArgs)
        FileHandle.standardError.write(Data("keyling-shell: could not start /bin/zsh: \(String(cString: strerror(errno)))\n".utf8))
        return 126
    }

    static func sandboxHint() -> Int32 {
        _ = FileHandle.standardInput.readDataToEndOfFile()
        return 0
    }
}
