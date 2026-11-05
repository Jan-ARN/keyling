import AppKit
import CryptoKit
import Foundation

let cliCommands: Set<String> = ["list", "fill", "clear", "add", "remove", "secret", "exec", "unlock", "lock", "help", "--help", "-h"]

private let usage = """
usage:
  devlogin list [--json]
      Show stored logins. Never shows passwords.
  devlogin fill <id> <email|password> --target ios|android|web [--device <udid|serial|pid>]
      android: types the value into the focused field.
      web:     types into the focused field of the Firefox started by the Firefox MCP. Refuses unless
               that field is a password field (for password) and the page matches the login's server.
      ios:     puts the value on the simulator pasteboard. Tap the focused field again, tap Paste,
               then run `devlogin clear`.
  devlogin clear [--device <udid>]
      Wipe the simulator pasteboard (and the Mac clipboard if it still holds the value).
  devlogin add <id> --email <email> [--name N] [--env dev|staging|prod|other] [--role R]
               [--description D] [--server S] [--platform both|web|mobile] [--no-agent]
      Password is read from stdin.
  devlogin remove <id>
  devlogin            (no arguments) opens the app
"""

struct CLIError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

private struct Args {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    init(_ raw: [String], flags known: Set<String>) throws {
        var it = raw.makeIterator()
        while let arg = it.next() {
            if arg.hasPrefix("--") {
                let key = String(arg.dropFirst(2))
                if known.contains(key) {
                    flags.insert(key)
                } else {
                    guard let value = it.next() else { throw CLIError("missing value for \(arg)") }
                    options[key] = value
                }
            } else {
                positional.append(arg)
            }
        }
    }
}

func runCLI(_ raw: [String]) -> Int32 {
    do {
        let command = raw[0]
        if ["secret", "exec", "unlock", "lock"].contains(command) {
            try SecretCLI.run(raw)
            return 0
        }
        let args = try Args(Array(raw.dropFirst()), flags: ["json", "no-agent"])
        switch command {
        case "list": try list(json: args.flags.contains("json"))
        case "fill": try fill(args)
        case "clear": try clear(device: args.options["device"])
        case "add": try add(args)
        case "remove":
            guard let id = args.positional.first else { throw CLIError("usage: devlogin remove <id>") }
            _ = try Keychain.get(id)
            try Keychain.delete(id)
            print("removed \(id)")
        default: print(usage + "\n" + SecretCLI.usage)
        }
        return 0
    } catch {
        FileHandle.standardError.write(Data("devlogin: \(error)\n".utf8))
        return 1
    }
}

private func list(json: Bool) throws {
    let accounts = try Keychain.list()
    if json {
        let rows = accounts.map { a -> [String: Any] in
            [
                "id": a.id, "name": a.name, "email": a.meta.email,
                "environment": a.meta.environment.rawValue, "role": a.meta.role,
                "description": a.meta.description, "server": a.meta.server, "platform": a.meta.platform.rawValue,
                "agentAllowed": a.meta.agentAllowed,
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        return
    }
    if accounts.isEmpty {
        print("No logins stored. Add one in the Dev Login app.")
        return
    }
    for a in accounts {
        let lock = a.meta.agentAllowed ? "" : "  [not for agents]"
        print("\(a.id)  (\(a.meta.environment.rawValue))  \(a.meta.email)\(lock)")
        let details = [a.meta.platform == .both ? nil : a.meta.platform.label.lowercased(),
                       a.meta.role.isEmpty ? nil : "role: \(a.meta.role)",
                       a.meta.server.isEmpty ? nil : "server: \(a.meta.server)"].compactMap { $0 }
        if !details.isEmpty { print("    " + details.joined(separator: ", ")) }
        if !a.meta.description.isEmpty { print("    " + a.meta.description) }
    }
}

private func fill(_ args: Args) throws {
    guard args.positional.count == 2, let target = args.options["target"],
          ["email", "password"].contains(args.positional[1]), ["ios", "android", "web"].contains(target)
    else { throw CLIError("usage: devlogin fill <id> <email|password> --target ios|android|web [--device <id>]") }
    let (id, field) = (args.positional[0], args.positional[1])

    let account = try Keychain.get(id)
    guard account.meta.agentAllowed else {
        throw CLIError("'\(id)' is not enabled for agents. Ask the user to fill it in or to allow it in the Dev Login app.")
    }
    guard account.meta.platform.allows(target: target) else {
        throw CLIError("'\(id)' is a \(account.meta.platform.label.lowercased()) login, so it can't be used with --target \(target). Pick another login.")
    }
    if target == "web" {
        // The app bundle reads the secret itself; it never passes through this process.
        return try WebFill.run(id: id, field: field, pid: args.options["device"])
    }
    let value = field == "email" ? account.meta.email : try Keychain.password(id)
    let device = args.options["device"]

    switch target {
    case "android":
        guard value.allSatisfy(\.isASCII) else { throw CLIError("adb can only type ASCII; this \(field) has other characters") }
        // `input text` turns %s into a space, so spaces are sent as %s. The value goes over
        // stdin to the device shell, never into this machine's argv.
        let escaped = value.replacingOccurrences(of: " ", with: "%s").replacingOccurrences(of: "'", with: "'\\''")
        let adbArgs = (device.map { ["-s", $0] } ?? []) + ["shell"]
        try run("adb", adbArgs, stdin: "input text '\(escaped)'\nexit\n", secret: value)
        print("ok: typed \(field) of \(id) into the focused field")
    default:
        try run("xcrun", ["simctl", "pbcopy", device ?? "booted"], stdin: value, secret: value)
        if field == "password" { try rememberPasteboard(value) }
        print("ok: \(field) of \(id) is on the simulator pasteboard. Tap the focused field again, tap Paste, then run `devlogin clear`.")
    }
}

private func add(_ args: Args) throws {
    guard let id = args.positional.first, let email = args.options["email"] else {
        throw CLIError("usage: devlogin add <id> --email <email> [...]  (password on stdin)")
    }
    guard id == slugify(id) else { throw CLIError("id may only contain lowercase letters, digits and dashes") }
    guard (try? Keychain.get(id)) == nil else { throw CLIError("'\(id)' already exists") }
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    let password = input.hasSuffix("\n") ? String(input.dropLast()) : input
    guard !password.isEmpty else { throw CLIError("no password on stdin") }

    var meta = AccountMeta()
    meta.email = email
    if let env = args.options["env"] {
        guard let e = AccountEnvironment(rawValue: env) else { throw CLIError("unknown env '\(env)'") }
        meta.environment = e
    }
    meta.role = args.options["role"] ?? ""
    meta.description = args.options["description"] ?? ""
    meta.server = args.options["server"] ?? ""
    if let platform = args.options["platform"] {
        guard let p = LoginPlatform(rawValue: platform) else { throw CLIError("unknown platform '\(platform)'") }
        meta.platform = p
    }
    meta.agentAllowed = !args.flags.contains("no-agent") && meta.environment != .prod
    try Keychain.add(Account(id: id, name: args.options["name"] ?? id, meta: meta), password: password)
    print("added \(id)")
}

// MARK: - iOS pasteboard cleanup

/// The Simulator syncs its pasteboard to the Mac, so remember a hash of what we put there
/// to clear the Mac clipboard only if it still holds our value.
private let pasteboardStateURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("devlogin/pasteboard-sha256")

private func sha256(_ s: String) -> String {
    SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

private func rememberPasteboard(_ value: String) throws {
    try FileManager.default.createDirectory(at: pasteboardStateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try sha256(value).write(to: pasteboardStateURL, atomically: true, encoding: .utf8)
}

private func clear(device: String?) throws {
    try run("xcrun", ["simctl", "pbcopy", device ?? "booted"], stdin: "", secret: nil)
    if let hash = try? String(contentsOf: pasteboardStateURL, encoding: .utf8),
       let current = NSPasteboard.general.string(forType: .string), sha256(current) == hash {
        NSPasteboard.general.clearContents()
    }
    try? FileManager.default.removeItem(at: pasteboardStateURL)
    print("ok: pasteboard cleared")
}

// MARK: - Subprocess

/// Runs a tool from PATH, feeding `stdin`. Error output is scrubbed of `secret`.
private func run(_ tool: String, _ args: [String], stdin input: String, secret: String?) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = [tool] + args
    let inPipe = Pipe(), outPipe = Pipe()
    p.standardInput = inPipe
    p.standardOutput = outPipe
    p.standardError = outPipe
    try p.run()
    inPipe.fileHandleForWriting.write(Data(input.utf8))
    try inPipe.fileHandleForWriting.close()
    var output = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    if let secret, !secret.isEmpty { output = output.replacingOccurrences(of: secret, with: "•••") }
    // adb shell exits 0 even when `input` fails, so treat any output as a failure there.
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard p.terminationStatus == 0, tool != "adb" || trimmed.isEmpty else {
        throw CLIError("\(tool) failed: \(trimmed.isEmpty ? "exit \(p.terminationStatus)" : trimmed)")
    }
}
