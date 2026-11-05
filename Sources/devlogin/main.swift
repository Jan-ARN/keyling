import AppKit

// One binary for both the app and the CLI, so keychain items the app creates are
// readable by the CLI without an extra "Allow" prompt.
let arguments = Array(CommandLine.arguments.dropFirst())
// Build-time only: build.sh renders the app icon with the same pixel art the app uses.
if arguments.first == "__render-icon", arguments.count == 2 {
    do { try IconRenderer.writeIconset(to: URL(fileURLWithPath: arguments[1])) } catch { print(error); exit(1) }
    exit(0)
}
if arguments.first == WebFill.helperCommand {
    exit(WebFill.helperMain(Array(arguments.dropFirst())))
}
if arguments.first == Agent.command {
    Agent.main()
}
if let first = arguments.first, cliCommands.contains(first) {
    exit(runCLI(arguments))
}

NSApplication.shared.setActivationPolicy(.regular)
DevLoginApp.main()
