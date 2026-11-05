import AppKit

// One binary for both the app and the CLI, so keychain items the app creates are
// readable by the CLI without an extra "Allow" prompt.
DebugSeams.refuseHalfConfigured()
let arguments = Array(CommandLine.arguments.dropFirst())
// Build-time only: build.sh renders the app icon with the same pixel art the app uses.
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
if arguments.first == "__stop-agent" {
    Agent.shutdown()
    exit(0)
}
if arguments.first == Agent.command {
    AgentServer.main()
}
if let first = arguments.first, cliCommands.contains(first) {
    exit(runCLI(arguments))
}

Callers.inApp = true
NSApplication.shared.setActivationPolicy(.regular)
DevLoginApp.main()
