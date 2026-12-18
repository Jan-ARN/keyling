import Darwin
import Foundation
import Security

/// `keyling browser chrome`: a real Chrome for an agent's test scripts. Inside the sandbox Chrome
/// aborts at launch: it registers with LaunchServices, which the sandbox denies so agents can't
/// start apps outside it. So Keyling starts Chrome outside, and the script connects over CDP.
///
/// The caller picks nothing but headless or not: flags like --renderer-cmd-prefix run any command,
/// so a passed-through argument would be an escape. Chrome must carry Google's signature, since
/// a sandboxed agent may write into an app the user owns. The profile is fresh and sits where the
/// sandbox can't write. Over CDP a script can open file:// URLs, so secret files are readable there.
enum AgentBrowser {
    static let command = "browser"
    static let chromeApp = "/Applications/Google Chrome.app"
    static var chromeExecutable: String { chromeApp + "/Contents/MacOS/Google Chrome" }
    /// Google LLC's team ID.
    static let chromeRequirement = #"anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV""#
    static let maxRunning = 4
    static let startWait: TimeInterval = 20
    static let profilesName = "browsers"
    static let pidFileName = "keyling-pid"
    static var profilesFolder: String { Support.path(profilesName) }

    static let usage = """
      keyling browser chrome [--headless]
          Starts Chrome outside the sandbox with a fresh profile and prints its DevTools endpoint
          (ws://127.0.0.1:<port>/devtools/browser/<id>). Connect with Playwright's
          chromium.connectOverCDP(endpoint) or Puppeteer's connect({ browserWSEndpoint }).
      keyling browser stop
          Quits every Chrome that `keyling browser` started and deletes its profile.
    """

    static func main(_ args: CommandArgs) throws {
        let sandboxed = ProcessInfo.processInfo.environment["KEYLING_SANDBOX"] == "1"
        let headless = args.flags.contains("headless")
        switch args.positional {
        case ["chrome"]: print(sandboxed ? try Agent.browser(headless: headless) : try launch(headless: headless))
        case ["stop"] where !headless: print(sandboxed ? try Agent.browserStop() : stopAll())
        default: throw CLIError("usage: keyling browser chrome [--headless] | keyling browser stop", kind: .usage)
        }
    }

    static func arguments(profile: String, headless: Bool) -> [String] {
        [chromeExecutable, "--remote-debugging-port=0", "--user-data-dir=\(profile)", "--no-first-run",
         "--no-default-browser-check"] + (headless ? ["--headless"] : []) + ["about:blank"]
    }

    /// Chrome writes the port it picked and the browser's path into this file once DevTools listens.
    static func endpoint(devToolsActivePort contents: String) -> String? {
        let lines = contents.split(whereSeparator: \.isNewline)
        guard lines.count >= 2, let port = Int(lines[0]), (1...65535).contains(port), lines[1].hasPrefix("/devtools/browser/") else { return nil }
        return "ws://127.0.0.1:\(port)\(lines[1])"
    }

    static func launch(headless: Bool) throws -> String {
        try checkChromeSignature()
        _ = stop(onlyExited: true)
        guard running().count < maxRunning else {
            throw CLIError("\(maxRunning) Keyling browsers already run; `keyling browser stop` quits them", kind: .retryLater(seconds: nil))
        }
        let profile = URL(fileURLWithPath: profilesFolder).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let env = ReleaseProcess.environment(home: Home.path, user: ReleaseProcess.userName, tmp: Home.temporary.path)
            .map { "\($0.key)=\($0.value)" }
        var pid: pid_t = 0
        let status = ChildProcess.spawnDetached(arguments(profile: profile.path, headless: headless), env: env, pid: &pid)
        guard status == 0 else {
            try? FileManager.default.removeItem(at: profile)
            throw CLIError("could not start Chrome: \(String(cString: strerror(status)))")
        }
        try String(pid).write(to: profile.appendingPathComponent(pidFileName), atomically: false, encoding: .utf8)
        let portFile = profile.appendingPathComponent("DevToolsActivePort")
        let deadline = Date().addingTimeInterval(startWait)
        while Date() < deadline {
            if let text = try? String(contentsOf: portFile, encoding: .utf8), let endpoint = endpoint(devToolsActivePort: text) { return endpoint }
            guard kill(pid, 0) == 0 else { break }
            usleep(100_000)
        }
        kill(pid, SIGTERM)
        try? FileManager.default.removeItem(at: profile)
        // An agent started from inside the sandbox is sandboxed too, and its Chrome aborts like any other.
        throw CLIError("Chrome did not start. If the Keyling app is not open, ask the user to open it, then try again", kind: .needsUser)
    }

    /// Quits the browsers `launch` started (or only forgets the ones that exited) and deletes their profiles.
    static func stopAll() -> String {
        let count = stop(onlyExited: false)
        return count == 0 ? "no Keyling browser runs" : "quit \(count) Keyling browser\(count == 1 ? "" : "s")"
    }

    private static func stop(onlyExited: Bool) -> Int {
        var quit = 0
        for (profile, pid) in profiles() {
            if let pid, isOurChrome(pid) {
                if onlyExited { continue }
                kill(pid, SIGTERM)
                quit += 1
                // Chrome writes into its profile while it quits; deleting earlier leaves a folder behind.
                for _ in 0..<50 where isOurChrome(pid) { usleep(100_000) }
            }
            try? FileManager.default.removeItem(atPath: profile)
        }
        return quit
    }

    static func running() -> [pid_t] {
        profiles().compactMap(\.pid).filter(isOurChrome)
    }

    private static func profiles() -> [(path: String, pid: pid_t?)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: profilesFolder)) ?? []
        return names.map { name in
            let path = profilesFolder + "/" + name
            let pid = (try? String(contentsOfFile: path + "/" + pidFileName, encoding: .utf8)).flatMap { pid_t($0) }
            return (path, pid)
        }
    }

    /// The pid may have been reused since; only a live Chrome binary counts.
    private static func isOurChrome(_ pid: pid_t) -> Bool {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard kill(pid, 0) == 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        return String(cString: buffer) == chromeExecutable
    }

    private static func checkChromeSignature() throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: chromeApp) as CFURL, [], &code) == errSecSuccess, let code else {
            throw CLIError("Google Chrome is not installed in /Applications", kind: .needsUser)
        }
        guard SecRequirementCreateWithString(chromeRequirement as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else {
            throw CLIError("\(chromeApp) is not signed by Google; Keyling won't start it", kind: .refused)
        }
    }
}
