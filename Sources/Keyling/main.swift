import AppKit

// One binary for both the app and the CLI, so keychain items the app creates are
// readable by the CLI without an extra "Allow" prompt.
DebugSeams.refuseHalfConfigured()
let arguments = Array(CommandLine.arguments.dropFirst())
// Claude Code's shell prefix: every command it runs goes through the sandbox.
if URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent == ShellSandbox.executableName {
    exit(ShellSandbox.main(arguments))
}
// Build-time only: build.sh renders the app icon (AppIcon.swift) into an iconset.
if arguments.first == "__render-icon", arguments.count == 2 {
    do { try IconRenderer.writeIconset(to: URL(fileURLWithPath: arguments[1])) } catch { print(error); exit(1) }
    exit(0)
}
if arguments.first == FillTools.clearLaterCommand {
    exit(FillTools.clearLaterMain(Array(arguments.dropFirst())))
}
if arguments.first == WebFill.helperCommand {
    exit(WebFill.helperMain(Array(arguments.dropFirst())))
}
if arguments.first == IOSFill.helperCommand {
    exit(IOSFill.helperMain(Array(arguments.dropFirst())))
}
// Claude Code's prompt hook: answered before anything else starts, so it adds only milliseconds.
if arguments.first == PromptGuard.command {
    exit(PromptGuard.main())
}
// Claude Code's tool hook: deletes and safety-file edits wait for the user.
if arguments.first == DeleteGuard.command {
    exit(DeleteGuard.main())
}
// Claude Code's after-tool hook: names Keyling when the sandbox refused something.
if arguments.first == SandboxHint.command {
    exit(SandboxHint.main())
}
if arguments.first == "__stop-agent" {
    Agent.shutdown()
    exit(0)
}
if arguments.first == Agent.command {
    AgentServer.main()
}
if let first = arguments.first, cliCommands.contains(first) {
    // Help never runs anything: `keyling scan --help` must not start a scan.
    if let words = CLIHelp.request(arguments) {
        print(CLIHelp.text(for: words))
        exit(0)
    }
    switch first {
    case "version", "--version":
        print(BuildStamp.current.versionText())
        exit(0)
    case "doctor" where arguments.contains("--target"):
        // What the fill helper sees in the MCP's Firefox: front app, page, focused element. No values.
        do {
            guard let i = arguments.firstIndex(of: "--target"), i + 1 < arguments.count, arguments[i + 1] == "web" else {
                throw CLIError("usage: keyling doctor --target web [--device <firefox pid>]", kind: .usage)
            }
            let device = arguments.firstIndex(of: "--device").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
            try WebFill.run(id: arguments.contains("--experiment") ? "experiment" : "-", field: WebFill.probeField, pid: device)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("keyling: \(ExitKind.message(for: error))\n".utf8))
            exit(ExitKind.of(error).code)
        }
    case "doctor", "status":
        exit(Doctor.main(short: first == "status"))
    default:
        exit(runCLI(arguments))
    }
}
// A mistyped command must not open the app window and hang the caller.
if let first = arguments.first, !isAppLaunchArgument(first) {
    FileHandle.standardError.write(Data("keyling: unknown command '\(first)'. Run `keyling help` for the list.\n".utf8))
    exit(64)
}

/// What macOS itself passes to an app: Launch Services' `-psn_…` process serial number, and
/// `-NS…` / `-Apple…` defaults overrides (`-AppleLanguages (de)`) from Xcode or `open --args`.
func isAppLaunchArgument(_ argument: String) -> Bool {
    ["-psn_", "-NS", "-Apple"].contains { argument.hasPrefix($0) }
}

Callers.inApp = true
NSApplication.shared.setActivationPolicy(.regular)
KeylingApp.main()
