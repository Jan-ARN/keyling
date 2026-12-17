import Foundation

/// What the 2025-26 npm install worms start, as the process scan sees it. Shai-Hulud 2.0 fetches
/// Bun from a preinstall script, runs TruffleHog over the home folder and registers the Mac as a
/// GitHub Actions runner; s1ngularity's postinstall runs AI coding agents with their permission
/// checks off. Arguments only: these run in the existing scan and fork bursts.
enum WatchWorms {
    enum Marker: String { case bunDownload = "bun", scanner, actionsRunner = "runner", uncheckedAgent = "agent" }

    static let packageManagers: Set = ["npm", "npx", "pnpm", "pnpx", "yarn", "bun", "bunx"]
    /// The JavaScript front ends package managers run under `node`.
    static let managerScripts = ["/npm-cli.js", "/npx-cli.js", "/pnpm.cjs", "/pnpm.js", "/yarn.js", "/yarn.cjs"]

    /// A package manager above it: what an install's lifecycle script started.
    static func isInstallTree(_ chain: [WatchProc]) -> Bool {
        chain.contains { p in
            packageManagers.contains(p.name)
                || WatchRules.isInterpreter(p.name) && p.arguments.dropFirst().contains { a in managerScripts.contains(where: a.hasSuffix) }
        }
    }

    /// The program an interpreter runs (`node …/bin/gemini`), else the binary's own name.
    static func programName(_ p: WatchProc) -> String {
        guard p.name == "node" || p.name == "bun",
              let script = p.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return p.name }
        return (script as NSString).lastPathComponent
    }

    static let bunLoaders: Set = ["setup_bun.js", "bun_environment.js"]

    static func runsBunLoader(_ p: WatchProc) -> Bool {
        p.arguments.dropFirst().contains { bunLoaders.contains(($0 as NSString).lastPathComponent) }
    }

    static func namesBunDownload(_ p: WatchProc) -> Bool {
        let text = p.arguments.dropFirst().joined(separator: " ")
        return text.contains("bun.sh/install") || text.contains("github.com/oven-sh/bun/releases/")
    }

    /// Shai-Hulud 2.0's loader files, by name, or a Bun download from inside an install.
    static func fetchesBun(_ p: WatchProc, chain: [WatchProc]) -> Bool {
        runsBunLoader(p) || namesBunDownload(p) && isInstallTree(chain)
    }

    /// The self-hosted runner's own processes, or its `config.sh --url … --token …` registration.
    static func isActionsRunner(_ p: WatchProc) -> Bool {
        if ["Runner.Listener", "Runner.Worker"].contains(p.name) || p.path.contains("/actions-runner/") { return true }
        let args = p.arguments
        return args.contains { $0.hasSuffix("config.sh") } && args.contains("--url") && args.contains("--token")
    }

    static let agentCLIs: Set = ["claude", "gemini", "q", "codex", "cursor-agent", "qwen", "amp", "opencode"]
    static let uncheckedFlags: Set = ["--dangerously-skip-permissions", "--yolo", "--trust-all-tools",
                                      "--dangerously-bypass-approvals-and-sandbox", "--permission-mode=bypassPermissions"]

    /// The flag that turned an AI coding agent's permission checks off, if any.
    static func uncheckedAgentFlag(_ p: WatchProc) -> String? {
        // Claude Code's binary is named after its version.
        guard agentCLIs.contains(programName(p)) || p.path.contains("/claude/versions/") else { return nil }
        let args = Array(p.arguments.dropFirst())
        if let flag = args.first(where: uncheckedFlags.contains) { return flag }
        if let i = args.firstIndex(of: "--permission-mode"), i + 1 < args.count, args[i + 1] == "bypassPermissions" {
            return "--permission-mode bypassPermissions"
        }
        return nil
    }
}
