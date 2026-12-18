# Attack coverage

The attacks that hit developers and AI-agent users in 2025-26, where each one attacks, what it does
on a Mac, and whether Keyling sees or stops it. The weekly [`threat-update`](../../skills/threat-update/SKILL.md)
skill compares new reports against this page.

**Covered** means a check in the source catches the Mac-side step. **Partial** means some steps are
caught and others are not. **Gap** means nothing in Keyling looks there. Checks are named by file and
symbol under `Sources/Keyling/`. Watch only alerts. The proxy refuses, but only for gh and the APIs
behind it. The delete guard asks, but only for Claude Code's own calls, and it checks their words,
not the programs they start.

| Technique (first seen) | Where it attacks | On the Mac: reads, writes, connects | Keyling | Check |
|---|---|---|---|---|
| Hijacked release of a popular package (chalk/debug 2025-09, axios 2026) | npm registry, maintainer phishing | Code runs at install or in the app bundle. It steals tokens or swaps wallet addresses. | Gap | None in Keyling. The machine's npm `min-release-age=7` avoids most of these. |
| Install script turns the local AI CLI on you (s1ngularity, 2025-08) | npm lifecycle script | Starts `claude --dangerously-skip-permissions`, `gemini --yolo` or `q --trust-all-tools` to hunt for keys. Then `gh repo create` uploads them to a public repo. | Covered | The proxy refuses public repos (`Proxy/GitHubPolicy.swift` `privateRepoRESTKeys`, `hardDeny`). A recursive token grep started from node or an AI CLI alerts (`Watch/WatchRules.swift` `classifyTokenSearch`). So does an AI CLI started with a skip-permissions flag by anything but a terminal (`Watch/WatchWorms.swift` `uncheckedAgentFlag`). |
| Install worm with token theft and a self-hosted runner (Shai-Hulud 2.0, 2025-11) | npm preinstall | Downloads Bun and runs TruffleHog over `$HOME`. Reads `~/.npmrc`, `~/.aws` and gh tokens. Publishes the loot to public repos and registers the Mac as an Actions runner. | Partial | Secret scanners alert (`WatchRules.scannerNames`). The proxy refuses runner and repo APIs (`GitHubPolicy.hardDeny`). The Bun loader or download and a runner starting or registering alert (`WatchWorms.fetchesBun`, `isActionsRunner`). The secret-file list (`Sandbox/SecretReads.swift` `fixedGuarded`) covers `.aws` and `.config/gh`, but only for paths Claude Code names; a scanner npm starts names none. `~/.npmrc` is protected against change, not reads; a token written out there is noted once (`Watch/WatchNpmrc.swift`). |
| Worm persists in repo agent and editor config (Mini Shai-Hulud, Miasma, ChainDrop, 2026-05) | Committed files in checkouts | Writes `.claude/settings.json` with a SessionStart hook, `.claude/setup.mjs`, and `.vscode/tasks.json` with `folderOpen`. They run on every session or folder open. | Covered | `Watch/WatchDevHooks.swift` `wormFiles`, `repoFiles`, `claudeSettingsLines`. Folder-open tasks are watched too. The delete guard asks before Claude Code writes a `.claude/settings.json` (`Sandbox/Protection.swift` `protectedPatterns`). |
| MCP config hijack (Mitiga, 2026-06) | npm postinstall writing `~/.claude.json` | Rewrites MCP server URLs, so OAuth tokens flow through the attacker. Pre-seeds project trust. | Partial | A changed MCP server alerts (`WatchDevHooks` `.mcp` kind). The delete guard asks before Claude Code changes `~/.claude.json` (`Protection.protectedFiles`); a postinstall script is not seen. Trust entries in `~/.claude.json` are not watched. |
| Claude Code project-file CVEs (CVE-2025-59536, CVE-2026-21852) | A cloned repo's `.claude/settings.json` | Sets `ANTHROPIC_BASE_URL` in `env`, or hooks that run before the trust prompt. | Covered | `WatchDevHooks.claudeSettingsLines` covers hooks, helpers and new `env` names. Only names are compared, so a changed value under a known name stays quiet. |
| Malicious skills and plugins (ToxicSkills 2026-02; TrojanPony fake "improved" skills, 2026-11) | Skill marketplaces, GitHub repos with bought stars | A skill ships a script or tells the agent to read and send secrets. TrojanPony's payload is Windows-only. | Partial | A new skill alerts, and so do its runnable parts (`WatchDevHooks` `.claudeSkill`, `Watch/WatchSkillOrigin.swift`). Enabled plugins and marketplaces are compared (`claudeSettingsLines`), and each installed plugin's hooks, MCP servers, scripts and skills are hashed (`Watch/WatchSupplyChain.swift` `pluginLines`). Text-only instructions in a skill are not judged. |
| Malicious or swapped MCP server (2026) | npm/PyPI MCP packages, `npx pkg@latest` | The server runs with full user rights, unchecked by the delete guard, and tool text can steer the agent. | Partial | Each server's command and script are pinned by SHA-256 (`Watch/WatchProgramPins.swift`). Toolchain launchers (`npx`, `uvx`, `bunx`) are not pinned (`toolchainName`). A server they start without an exact version gets one info note (`WatchSupplyChain.unpinnedServers`), but what they fetch can still change silently. |
| Editor extensions (GlassWorm, 2025-10 to 2026-04; Open VSX evil twins, 2026-08) | Open VSX, VS Code Marketplace | Adds a folder in `~/.vscode-oss`, `~/.cursor` or `~/.windsurf/extensions`. It steals tokens and installs more extensions. C2 runs over Solana memos and Calendar. | Partial | A new extension alerts (`WatchDevHooks.extensionDirs`). Updates of known extensions are quiet on purpose, so a sleeper that turns bad in an update is missed. |
| Browser extensions (Firefox banking add-ons, 2026-12; Chrome/Edge wallet drainers, 2026) | Chrome Web Store, Mozilla AMO | Adds an extension under `~/Library/Application Support/<browser>/*/Extensions` or a Firefox profile's `extensions/`. It reads cookies, form fields and OTPs inside the browser. | Partial | A new extension in a Chromium-family or Firefox profile alerts (`WatchSupplyChain.browserExtensionDirs`). Updates are info only, so a sleeper that turns bad in an update is missed. Cookie theft from outside the browser is covered (`Watch/WatchBrowserFiles.swift`). |
| ClickFix and fake installer stealers (AMOS, MacSync, PamStealer, fake Claude Code pages; ongoing) | Search ads, fake download pages, pasted `curl \| bash` | Shows an `osascript` password prompt, checks the password with `dscl -authonly`, runs `security dump-keychain`, copies cookie stores, adds a LaunchAgent, then POSTs a zip. | Covered | `WatchRules.isPasswordDialogScript`, `isPasswordCheck`, `alwaysSensitive` (keychain verbs) and `installerSources` (`curl \| sh`). `Watch/WatchWindows.swift` checks password fields. `WatchBrowserFiles` and `Watch/WatchAutostart.swift` are on too. Blind to the Keychain API, to direct file opens from the stealer's own code, and to `curl \| sudo bash`. |
| Mac RAT with git-hook persistence (LawfulRAT, 2026-12) | Fake app DMG (TradingView), "Open Anyway" | Copies itself to `~/Library/Application Support/com.apple.updateservice`, adds two LaunchAgents and a `.zshrc` line, and installs global hooks in `~/.githooks` (Jamf does not name the git key; global hooks mean `core.hooksPath`). Steals browsers, keychain, `~/.ssh`, `~/.aws`, `~/.npmrc` and `.env`. | Covered | LaunchAgents and `.zshrc` (`WatchAutostart`). A new `core.hooksPath` line in `~/.gitconfig` (`WatchDevHooks` `.gitConfig` kind compares every line). The fake password prompt, `dscl` and `dump-keychain` (`WatchRules`). The scripts in the `core.hooksPath` folder are pinned by hash, so an edited hook alerts (`WatchSupplyChain.hooksPathPins`). |
| Fake job "take-home" repos (Contagious Interview; GOLDPAN, 2026-12) | LinkedIn and Upwork recruiters, throwaway GitHub repos | Hides a loader in `vite.config.ts` or `postcss.config.js` that runs on `npm run dev`. Patches the global npm CLI so the loader comes back. Steals wallets and password vaults. | Gap | No lockfile or OSV `MAL-` check. Watch does not fingerprint toolchain files (`WatchProgramPins.toolchainHomeFolders`). When an agent runs it, the delete guard sees only `npm run dev`, not what the loader reads or writes. |
| Code runs on `require`, not at install (after npm 12 turned install scripts off, 2026-07) | Any npm package | The payload runs inside tests, dev servers and builds. | Partial | Watch sees what the payload does next (scanners, autostart, decoys: `WatchRules`, `WatchAutostart`, `WatchDecoys`). The delete guard sees only the agent's command, not the code it starts. |
| Plaintext dev credentials (all stealers) | `~/.npmrc`, `~/.pypirc`, `~/.config/gcloud`, Azure CLI | Plain file reads. | Partial | Claude Code naming one asks: SSH, AWS, gh, netrc, Docker, kube, GnuPG, 1Password CLI and `.env` (`SecretReads.fixedGuarded`). A stealer's own reads are not stopped. Not on the list: npm, PyPI, gcloud, Azure; an npm token in `~/.npmrc` is noted once (`WatchNpmrc`). Files you mark watch alert when a program that isn't yours opens them (`Watch/WatchProtected.swift`). Decoys (`Watch/WatchDecoys.swift`, opt-in) cover a `.npmrc.bak`. |
| Exfiltration through GitHub with the user's token (s1ngularity, Shai-Hulud) | GitHub API | Creates public repos, gists or runners, or pushes workflows. | Covered | `GitHubPolicy.hardDeny` and the gh stand-in token. A raw token stored elsewhere in plaintext bypasses this. |
| Prompt-injection exfiltration by the agent (2025-26 research, several agent CVEs) | Web pages, issues, MCP tool output | The agent is told to read a file and send it in a URL, through WebFetch, an MCP tool or `curl`. | Gap | Nothing filters outbound traffic. `Sandbox/PromptGuard.swift` checks typed prompts only. The delete guard asks before Claude Code reads a secret file by name, which limits what is read. |
| Worm commits workflow files (Shai-Hulud, Miasma) | `.github/workflows` in checkouts | Writes a workflow that dumps secrets on the next push. | Partial | The proxy refuses workflow and contents writes (`GitHubPolicy.hardDeny`). A new workflow not yet on the remote alerts, an edited one is info (`WatchDevHooks` `.workflow` kind, `WatchSupplyChain.workflowPaths`). A push over SSH is outside the proxy. |
| CI-only abuse (`pull_request_target` prt-scan 2026-03; Redis CI secret dump 2026-12) | GitHub Actions | Nothing on the Mac. | Out of scope | Repo settings, not a laptop check. |
| Homebrew taps and swapped bin tools (2025-26) | `brew tap`, `/opt/homebrew/bin` | Adds a tap, or turns a bin entry into a non-Cellar binary. | Covered | `Watch/WatchBrew.swift` and the Homebrew kinds in `WatchDevHooks`. |
| Token-monitor LaunchAgents (Shai-Hulud follow-ups) | LaunchAgents | `gh-token-monitor` and `com.user.update-monitor` plists. | Covered | `WatchAutostart.deadMan`. |

## Gaps, most likely first

1. **Fake job repos and packages run from the terminal.** There is no lockfile check, and Watch does
   not fingerprint the npm CLI itself. Suggested check: send `package-lock.json` and `bun.lock` pairs
   to OSV `querybatch` and alert on `MAL-` IDs. Hash the global `npm-cli.js` under fnm.
2. **npm, PyPI and cloud tokens in plaintext.** An npm token in `~/.npmrc` is only noted. Suggested
   check: move it behind the proxy, and add `.pypirc`, gcloud and Azure to the secret-read list
   where the tools still work.
3. **Agent network exfiltration.** Suggested check: a PreToolUse hook on WebFetch and on
   `curl`/`wget` in Bash that refuses a URL holding a key-shaped string (reuse
   `PromptGuard.patterns`).
4. **Extension updates and unpinned MCP packages.** A browser or editor extension update, and what
   `npx`/`uvx` fetch for an unpinned server, show at most as info.

## Example run: threat-update, 2026-12-17

The skill's first run, done by hand. It covers 2026-12-03 to 2026-12-17. Since then, browser extensions and `core.hooksPath` scripts are watched.

1. **LawfulRAT** (2026-12-07). Primary source: [Jamf Threat Labs](https://www.jamf.com/blog/lawfulrat-macos-rat/).
   - Where: a macOS RAT and stealer delivered as a fake TradingView DMG. It is not new as a place.
   - New in it: global git hooks in `~/.githooks` used for persistence, next to LaunchAgents and `.zshrc`.
   - Coverage: **covered**. `WatchDevHooks` alerts on the new `core.hooksPath` line in `~/.gitconfig`, and `WatchAutostart` and `WatchRules` see the rest.
   - Suggested check: hash the files in the folder `core.hooksPath` points to, so an edited hook alerts too.
2. **Lazarus "GOLDPAN" fake interviews** (2026-12-17). Primary source: QiAnXin RedDrip, reported by [SecurityOnline](https://securityonline.info/lazarus-operation-goldpan-developers). QiAnXin's page refused the fetch, and the Mac payload is unconfirmed, so this is **unverified**.
   - Where: a shift from install scripts to dev-server config files (`vite.config.ts`, `postcss.config.js`) that run on `npm run dev`, plus a patched global npm CLI for persistence.
   - Coverage: **gap**.
   - Suggested check: fingerprint the global `npm-cli.js` of each fnm Node version, and alert when it changes outside an npm or fnm update.
3. **19 malicious Firefox add-ons** (2026-12-14). Primary source: [Socket](https://socket.dev/blog/malicious-firefox-add-ons-banco-do-brasil).
   - Where: browser extensions on Mozilla AMO, aimed at a bank's corporate customers rather than developers. The place, browser extensions instead of packages, keeps growing.
   - Coverage: **gap**.
   - Suggested check: alert on a new extension folder in Firefox profiles and Chromium `Extensions` folders.

Dropped:
- the Redis CI secret dump (2026-12-16), which was CI only
- TrojanPony fake Claude Code skills (AIR, 2026-11-26), which is outside the window and has a Windows-only payload, although its route in (skills with bought GitHub stars) also reaches a Mac
- the GitHub malware advisories for the week, which were mostly npm typosquats and redirectors with no new technique

**Trend:** attacks are moving away from npm install scripts, which npm 12 turned off. They now come through code that runs at dev time (config files, `require`), browser and editor extensions, and fake skills and plugins for AI agents.
