import AppKit
import Foundation
import LocalAuthentication
import UserNotifications

/// Claude Code's PreToolUse hook. The kernel-level block lives in `ShellSandbox` (keyling-shell):
/// there, deleting in the home folder fails whatever runs it. This hook is the way through it.
/// For a Bash call that looks like a delete, it runs the command once in a sandbox that forbids
/// every write, all network and signals, with `rm` and friends replaced by stubs that record
/// their expanded targets. Targets that would really be lost are shown to the user in plain words;
/// if they approve (popup, then Touch ID) the command gets a one-time pass for exactly those
/// targets. For Write and Edit it asks before Claude changes a file that controls the protection,
/// and for a plain git call before git changes one (`GitSafetyChanges`).
///
/// A crash, timeout or refusal here costs nothing in the code folders: without a pass the sandbox
/// still refuses. Elsewhere in home the kernel lets deletes through, so there this popup is all.
///
/// Without keyling-shell (no `CLAUDE_CODE_SHELL_PREFIX`) this popup is the only check: an approved
/// delete just runs and git is not limited. A delete git can restore, or of a file Claude just made,
/// goes without asking (`RestorableDeletes`), one the preview can't list asks with the command shown,
/// and a script's own deletes run with a notification.
enum DeleteGuard {
    static let command = "delete-guard"
    static let previewTimeout: TimeInterval = 15
    static let factsBudget: TimeInterval = 4
    static let maxListedTargets = 50

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    /// git and its global options, up to the subcommand.
    private static let gitSubcommand = #"\bgit\s+((-C|-c)\s+\S+\s+|-\S+\s+)*"#

    static let gitDeletePatterns: [NSRegularExpression] = [
        gitSubcommand + #"(clean|worktree\s+remove|restore|checkout|rm(?![^\n;&|]*\s--cached\b))\b"#,
        gitSubcommand + #"(reset\s[^\n;&|]*--hard|switch\s([^\n;&|]*\s)?(-f|--force|--discard-changes)\b|stash\s+(-\S+\s+)*(drop|clear)\b)"#,
    ].map(regex)

    static let deletePatterns: [NSRegularExpression] = gitDeletePatterns + [
        #"(^|[\s;&|(`$'"])(sudo\s+|command\s+|exec\s+|env\s+|xargs\s+(-\S+\s+)*|\\)?(/usr)?(/bin/)?(?<!git\s)(rm|rmdir|unlink|shred|srm)(\s|$|;|\))"#,
        #"\bfind\b[^\n;&|]*\s-delete\b"#,
        #"\brsync\b[^\n;&|]*--delete"#,
        #"\bmv\b[^\n;&|]*\s/dev/null\b"#,
        #"\bdiskutil\s+(erase|zero|secureErase|reformat)"#,
        #"\bdd\b[^\n;&|]*\bof="#,
    ].map(regex)

    /// Deletes a script does itself: they still need the user, but the preview can't list them.
    static let scriptPatterns: [NSRegularExpression] = [
        #"\bshutil\.rmtree\b|\bos\.(remove|unlink|rmdir|removedirs)\b|\.unlink\(|\.rmtree\("#,
        #"\bfs\.(rm|rmSync|rmdir|rmdirSync|unlink|unlinkSync)\b|\brimraf\b"#,
        #"\bFileUtils\.(rm|remove)|\bremove_dir_all\b|\bremove_file\b|\bremoveItem\(atPath"#,
    ].map(regex)

    static func matches(_ patterns: [NSRegularExpression], _ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    /// `sed -i` writes a new copy and renames it over the file: a delete to the sandbox. (`perl -i`
    /// can't be passed: its work file has a random name the sandbox refuses to rename.)
    static let inPlaceEditPatterns: [NSRegularExpression] = [#"\bsed\b[^\n;&|]*\s-[A-Za-z]*i"#].map(regex)

    /// A plain `mv`: in the code folders the sandbox refuses it like a delete, so it gets a pass too.
    static let movePattern = regex(#"(^|[\s;&|(])(command\s+|exec\s+)?(/bin/)?(?<!git\s)mv\s"#)

    static func looksLikeDelete(_ command: String) -> Bool {
        matches(deletePatterns, command) || matches(scriptPatterns, command) || matches(inPlaceEditPatterns, command)
    }

    static let interpreters = #"eval|source|\.|sh|bash|zsh|dash|ksh|fish|csh|tcsh|pwsh|ssh|su|sudo|xargs|parallel|osascript|"#
        + #"python[0-9.]*|pypy[0-9.]*|node|nodejs|deno|bun|tsx|ts-node|ruby|irb|perl|php|lua|luajit|swift|Rscript|tclsh|"#
        + #"expect|awk|gawk|crontab|at"#

    /// Commands that run quoted text or stdin as code; their quotes and heredocs can't be skipped.
    /// Only a program in command position counts, so `deploy.sh` and `~/.ssh` don't.
    static let runsQuotedText = regex(
        #"(?:^|[;&|(`{\n]|\$\(|(?<![\w-])(?:then|do|else|elif|if|while|until|-exec|-execdir|-ok|-okdir)\s)\s*"#
            + #"(?:(?:env|command|exec|builtin|nohup|time|nice|caffeinate|!)(?:\s+-\S+(?:\s+\d+)?)*\s+"#
            + #"|g?timeout\s+(?:-\S+\s+)*\S+\s+|[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*"#
            + #"["']?(?:\S*/)?(?:"# + interpreters + #")(?=["']?(?:\s|$|;|\)|&|\|))|\s-c\s"#)

    /// The command with the bodies of heredocs that are data blanked (`cat > f <<'EOF'`,
    /// `git commit -F - <<'EOF'`). A heredoc is code when its pipeline runs an interpreter, or when
    /// the file it writes is named again later (`cat > x.sh <<'EOF' … EOF` then `./x.sh`).
    /// `$(…)` and backticks in a body with an unquoted delimiter still run, so they stay.
    /// Unchanged when a heredoc can't be read with certainty.
    static func withoutDataHeredocs(_ command: String) -> String {
        guard command.contains("<<") else { return command }
        return blankingHeredocBodies(command) ?? command
    }

    private static let writtenFile = regex(#"(?:(?<![0-9&])>>?|\btee(?:\s+-\S+)*)\s*["']?([^\s"';&|<>()]+)"#)

    /// The pipeline around a heredoc operator: from the start of its command to the end of its line,
    /// `|` included, up to `;`, `&&` or `||`.
    private static func isCode(pipelineAround op: Int, in c: [Character], after rest: String) -> Bool {
        var start = op
        while start > 0, !";&|(`\n".contains(c[start - 1]) { start -= 1 }
        var end = op
        while end < c.count, c[end] != "\n", c[end] != ";", !(c[end] == "&" && end + 1 < c.count && c[end + 1] == "&"),
              !(c[end] == "|" && end + 1 < c.count && c[end + 1] == "|") { end += 1 }
        let pipeline = String(c[start..<end])
        if matches([runsQuotedText], pipeline) { return true }
        let range = NSRange(pipeline.startIndex..., in: pipeline)
        return writtenFile.matches(in: pipeline, range: range).contains { m in
            guard let r = Range(m.range(at: 1), in: pipeline) else { return true }
            let name = (String(pipeline[r]) as NSString).lastPathComponent
            return name.isEmpty || name == "-" ? false : rest.contains(name)
        }
    }

    private enum Frame { case code(parens: Int, arithmetic: Bool), single, double }

    /// Nil when a heredoc has no end line or its delimiter can't be read.
    private static func blankingHeredocBodies(_ command: String) -> String? {
        let c = Array(command)
        var out = c
        var stack: [Frame] = [.code(parens: 0, arithmetic: false)]
        var pending: [(delimiter: String, stripTabs: Bool, expands: Bool, op: Int)] = []
        var i = 0
        func at(_ k: Int) -> Character? { k < c.count ? c[k] : nil }
        while i < c.count {
            let ch = c[i]
            switch stack[stack.count - 1] {
            case .single:
                if ch == "'" { stack.removeLast() }
                i += 1
            case .double:
                if ch == "\\" { i += 2; continue }
                if ch == "\"" { stack.removeLast() } else if ch == "$" && at(i + 1) == "(" {
                    let arithmetic = at(i + 2) == "("
                    stack.append(.code(parens: 0, arithmetic: arithmetic))
                    i += arithmetic ? 3 : 2
                    continue
                }
                i += 1
            case .code(let parens, let arithmetic):
                if ch == "\\" { i += 2; continue }
                if ch == "'" { stack.append(.single); i += 1; continue }
                if ch == "\"" { stack.append(.double); i += 1; continue }
                if ch == "#" && !arithmetic && (i == 0 || " \t\n;&|(".contains(c[i - 1])) {
                    while i < c.count && c[i] != "\n" { i += 1 }
                    continue
                }
                if ch == "(" {
                    let arith = at(i + 1) == "(" && !arithmetic
                    if ch == "(" && (i > 0 && c[i - 1] == "$" || arith) {
                        stack.append(.code(parens: 0, arithmetic: arith))
                        i += arith ? 2 : 1
                        continue
                    }
                    stack[stack.count - 1] = .code(parens: parens + 1, arithmetic: arithmetic)
                    i += 1
                    continue
                }
                if ch == ")" {
                    if parens > 0 {
                        stack[stack.count - 1] = .code(parens: parens - 1, arithmetic: arithmetic)
                    } else if stack.count > 1 {
                        stack.removeLast()
                        if arithmetic && at(i + 1) == ")" { i += 1 }
                    }
                    i += 1
                    continue
                }
                if ch == "<" && at(i + 1) == "<" && at(i + 2) != "<" && !arithmetic {
                    var j = i + 2
                    let stripTabs = at(j) == "-"
                    if stripTabs { j += 1 }
                    while let s = at(j), s == " " || s == "\t" { j += 1 }
                    var delimiter = ""
                    var expands = true
                    var quote: Character?
                    while let d = at(j) {
                        if let q = quote {
                            if d == q { quote = nil } else { delimiter.append(d) }
                        } else if d == "'" || d == "\"" {
                            quote = d; expands = false
                        } else if d == "\\" {
                            expands = false
                            j += 1
                            if let e = at(j) { delimiter.append(e) }
                        } else if " \t\n;&|()<>".contains(d) {
                            break
                        } else {
                            delimiter.append(d)
                        }
                        j += 1
                    }
                    guard quote == nil, !delimiter.isEmpty else { return nil }
                    pending.append((delimiter, stripTabs, expands, i))
                    i = j
                    continue
                }
                if ch == "\n" && !pending.isEmpty {
                    var line = i + 1
                    var bodies: [(lines: [Range<Int>], expands: Bool, op: Int)] = []
                    for doc in pending {
                        var found = false
                        var lines: [Range<Int>] = []
                        while line < c.count {
                            var end = line
                            while end < c.count && c[end] != "\n" { end += 1 }
                            var text = String(c[line..<end])
                            if doc.stripTabs { text = String(text.drop { $0 == "\t" }) }
                            if text == doc.delimiter {
                                line = end + 1
                                found = true
                                break
                            }
                            lines.append(line..<end)
                            line = end + 1
                        }
                        guard found else { return nil }
                        bodies.append((lines, doc.expands, doc.op))
                    }
                    let rest = line < c.count ? String(c[line...]) : ""
                    for body in bodies where !isCode(pipelineAround: body.op, in: c, after: rest) {
                        for range in body.lines { blank(&out, range, keepingSubstitutions: body.expands) }
                    }
                    pending = []
                    i = line
                    continue
                }
                i += 1
            }
        }
        return String(out)
    }

    /// Spaces for the body text; with `keepingSubstitutions`, `$(…)` and backticks stay as written.
    private static func blank(_ out: inout [Character], _ range: Range<Int>, keepingSubstitutions: Bool) {
        var depth = 0
        var tick = false
        var k = range.lowerBound
        while k < range.upperBound {
            let ch = out[k]
            if keepingSubstitutions {
                if ch == "`" { tick.toggle(); k += 1; continue }
                if ch == "$" && k + 1 < range.upperBound && out[k + 1] == "(" { depth += 1; k += 2; continue }
                if depth > 0 && ch == "(" { depth += 1 } else if depth > 0 && ch == ")" { depth -= 1; k += 1; continue }
                if depth > 0 || tick { k += 1; continue }
            }
            out[k] = " "
            k += 1
        }
    }

    /// A delete word outside quoted literals and data heredocs, e.g. not one in `gh pr create --body "… rm …"`.
    /// `$(…)` and backticks inside double quotes still run, so they stay visible.
    static func deletesOutsideQuotes(_ command: String) -> Bool {
        let command = withoutDataHeredocs(command)
        if matches([runsQuotedText], command) { return matches(deletePatterns, command) }
        var kept = ""
        var quote: Character?
        var escaped = false
        var substitution = 0
        for c in command {
            if escaped { escaped = false; kept.append(quote == nil || substitution > 0 ? c : " "); continue }
            if c == "\\" && quote != "'" { escaped = true; kept.append(c); continue }
            switch quote {
            case "'":
                if c == "'" { quote = nil }
                kept.append(c == "'" ? c : " ")
            case "\"":
                if substitution > 0 {
                    if c == "(" { substitution += 1 } else if c == ")" { substitution -= 1 }
                    kept.append(c)
                } else if c == "\"" {
                    quote = nil; kept.append(c)
                } else if c == "(" && kept.hasSuffix("$") {
                    substitution = 1; kept.append(c)
                } else if c == "`" || c == "$" {
                    kept.append(c)
                } else {
                    kept.append(" ")
                }
            default:
                if c == "'" || c == "\"" { quote = c }
                kept.append(c)
            }
        }
        return matches(deletePatterns, kept)
    }

    // MARK: Preview

    struct Target: Equatable {
        var tool: String
        /// Absolute, or "" when the command passed an empty argument.
        var path: String
        /// For `mv`: where the source lands (inside the destination when that is a folder).
        var movedTo: String? = nil
    }

    struct Preview {
        var targets: [Target] = []
        var notes: [String] = []
        /// False when the preview didn't start or was stopped: then finding nothing says nothing.
        var finished = true
        /// A stub that deletes ran. If none did, a step before the delete failed in the preview
        /// (it refuses every write), a branch skipped it, or the preview didn't run at all.
        var reached = false
    }

    /// `rm` and the other deleters record each operand (after `--`, or not starting with a dash).
    private static let recorder = #"""
    #!/bin/bash
    tool=${0##*/}
    : >> "$KEYLING_DELETE_LOG.reached"
    end=0
    for a in "$@"; do
      if (( ! end )) && [[ $a == -- ]]; then end=1; continue; fi
      if (( ! end )) && [[ $a == -?* ]]; then continue; fi
      printf '%s\t%s\t%s\0' "$tool" "$(pwd -P)" "$a" >> "$KEYLING_DELETE_LOG"
    done
    exit 0
    """#

    private static let findStub = #"""
    #!/bin/bash
    args=(); del=0
    for a in "$@"; do if [[ $a == -delete ]]; then args+=(-print); del=1; else args+=("$a"); fi; done
    if (( del )); then
      : >> "$KEYLING_DELETE_LOG.reached"
      /usr/bin/find "${args[@]}" 2>/dev/null | while IFS= read -r p; do
        printf 'find -delete\t%s\t%s\0' "$(pwd -P)" "$p" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    exec /usr/bin/find "$@"
    """#

    private static let gitStub = #"""
    #!/bin/bash
    real=$(PATH="$KEYLING_REAL_PATH" command -v git)
    dir=$(pwd -P); i=1; sub=; rest=()
    args=("$@")
    while (( i <= $# )); do
      a=${!i}
      if [[ -z $sub && $a == -C ]]; then i=$((i+1)); dir=$(cd "$dir" && cd "${!i}" && pwd -P); i=$((i+1)); continue; fi
      if [[ -z $sub && $a == -c ]]; then i=$((i+2)); continue; fi
      if [[ -z $sub && $a != -* ]]; then sub=$a; i=$((i+1)); continue; fi
      [[ -n $sub ]] && rest+=("$a")
      i=$((i+1))
    done
    case $sub in clean|worktree|reset|restore|checkout|switch|rm|stash) : >> "$KEYLING_DELETE_LOG.reached";; esac
    if [[ $sub == clean ]]; then
      keep=()
      for a in "${rest[@]}"; do
        # -n replaces the force flags; -q would hide the list.
        case $a in --force|--quiet) ;; --*) keep+=("$a");; -*) a=${a//[fq]/}; [[ $a != - ]] && keep+=("$a");; *) keep+=("$a");; esac
      done
      (cd "$dir" && GIT_OPTIONAL_LOCKS=0 "$real" clean -n "${keep[@]}") 2>/dev/null | sed -n 's/^Would remove //p' | while IFS= read -r p; do
        printf 'git clean\t%s\t%s\0' "$dir" "$p" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    if [[ $sub == worktree && ${rest[0]} == remove ]]; then
      for a in "${rest[@]:1}"; do
        [[ $a == -* ]] && continue
        printf 'git worktree remove\t%s\t%s\0' "$dir" "$a" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    top=$(cd "$dir" && "$real" rev-parse --show-toplevel 2>/dev/null)
    discard=0; paths=(); dashes=0; words=(); skip=0; action=; fromIndex=0; merge=0
    if [[ $sub == rm && " ${rest[*]} " != *" --cached "* ]]; then
      for a in "${rest[@]}"; do if (( dashes )); then paths+=("$a"); elif [[ $a == -- ]]; then dashes=1; elif [[ $a != -* ]]; then paths+=("$a"); fi; done
      (cd "$dir" && GIT_OPTIONAL_LOCKS=0 "$real" ls-files -z --full-name -- "${paths[@]}") 2>/dev/null | while IFS= read -r -d '' p; do
        printf 'git rm\t%s\t%s\0' "$top" "$p" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    if [[ $sub == stash ]]; then
      for a in "${rest[@]}"; do [[ $a != -* ]] && { action=$a; break; }; done
      if [[ $action == drop || $action == clear ]] && (cd "$dir" && "$real" rev-parse -q --verify refs/stash) >/dev/null 2>&1; then
        common=$(cd "$dir" && "$real" rev-parse --path-format=absolute --git-common-dir)
        printf 'git stash %s\t%s\t%s\0' "$action" "$common" "$common/refs/stash" >> "$KEYLING_DELETE_LOG"
        exit 0
      fi
    fi
    # Discards: the changed files they would overwrite with the committed version.
    case $sub in
      reset) for a in "${rest[@]}"; do [[ $a == --hard ]] && discard=1; done;;
      restore) discard=1; fromIndex=1
        for a in "${rest[@]}"; do case $a in --staged|-S) discard=0;; esac; done
        for a in "${rest[@]}"; do case $a in --staged|-S|--source*|-s*) fromIndex=0;; -m|--merge) merge=1;; esac; done
        for a in "${rest[@]}"; do case $a in --worktree|-W) discard=1;; -*) ;; *) paths+=("$a");; esac; done;;
      checkout|switch)
        for a in "${rest[@]}"; do
          if (( skip )); then skip=0; continue; fi
          if (( dashes )); then paths+=("$a"); continue; fi
          case $a in
            --) dashes=1; discard=1;;
            -f|--force|--discard-changes) discard=1;;
            -m|--merge) merge=1;;
            -b|-B|-c|-C|--orphan) skip=1;;
            -*) ;;
            *) words+=("$a");;
          esac
        done
        # git's own rule: the first word is a commit if it names one; what follows are paths.
        # Paths with no commit before them come from the index.
        if [[ $sub == checkout ]] && (( ! dashes && ${#words[@]} )); then
          fromIndex=1
          (cd "$dir" && "$real" rev-parse -q --verify "${words[0]}^{commit}") >/dev/null 2>&1 && { words=("${words[@]:1}"); fromIndex=0; }
          (( ${#words[@]} )) && { paths=("${words[@]}"); discard=1; }
        elif [[ $sub == checkout ]] && (( dashes && ! ${#words[@]} )); then
          fromIndex=1
        fi;;
    esac
    # From the index only unstaged changes are lost. A conflicted file holds git's markers, which
    # `checkout --ours/--theirs` replaces and `checkout -m` brings back, so it is not counted;
    # -m itself overwrites whatever was resolved by hand, so it is.
    against=(HEAD); conflicted=; (( fromIndex && ! merge )) && against=()
    if (( discard )); then
      (( fromIndex && ! merge )) && conflicted=$(cd "$dir" && GIT_OPTIONAL_LOCKS=0 "$real" diff --name-only --diff-filter=U -- "${paths[@]}" 2>/dev/null)
      (cd "$dir" && GIT_OPTIONAL_LOCKS=0 "$real" diff --name-only "${against[@]}" -- "${paths[@]}") 2>/dev/null | sort -u | grep -vxF -e "$conflicted" | while IFS= read -r p; do
        printf 'git %s\t%s\t%s\0' "$sub" "$top" "$p" >> "$KEYLING_DELETE_LOG"
      done
      exit 0
    fi
    GIT_OPTIONAL_LOCKS=0 exec "$real" "$@"
    """#

    private static let rsyncStub = #"""
    #!/bin/bash
    real=$(PATH="$KEYLING_REAL_PATH" command -v rsync)
    case " $* " in
      *" --delete"*)
        : >> "$KEYLING_DELETE_LOG.reached"
        "$real" -n "$@" 2>/dev/null | sed -n 's/^deleting //p' | while IFS= read -r p; do
          printf 'rsync --delete\t%s\t%s\0' "$(pwd -P)" "${@: -1}/$p" >> "$KEYLING_DELETE_LOG"
        done
        exit 0;;
    esac
    exec "$real" "$@"
    """#

    /// `sed -i` records the files it would replace; without -i it runs as usual. BSD sed: `-i ''`
    /// takes the suffix as its own word, `-i.bak` glued; without -e or -f the first operand is the script.
    private static let sedStub = #"""
    #!/bin/bash
    real=$(PATH="$KEYLING_REAL_PATH" command -v sed)
    inplace=0; script=0; files=(); skip=0
    for a in "$@"; do
      if (( skip )); then skip=0; continue; fi
      case $a in
        -i) inplace=1; skip=1;;
        -i*) inplace=1;;
        -e|-f) script=1; skip=1;;
        -*) ;;
        *) if (( script )); then files+=("$a"); else script=1; fi;;
      esac
    done
    (( inplace )) || exec "$real" "$@"
    for f in "${files[@]}"; do printf 'sed -i\t%s\t%s\0' "$(pwd -P)" "$f" >> "$KEYLING_DELETE_LOG"; done
    exit 0
    """#

    /// `mv` records each source with where it would land.
    private static let mvStub = #"""
    #!/bin/bash
    : >> "$KEYLING_DELETE_LOG.reached"
    ops=(); end=0
    for a in "$@"; do
      if (( ! end )) && [[ $a == -- ]]; then end=1; continue; fi
      if (( ! end )) && [[ $a == -?* ]]; then continue; fi
      ops+=("$a")
    done
    n=${#ops[@]}
    (( n >= 2 )) || exit 0
    dest=${ops[n-1]}
    for src in "${ops[@]:0:n-1}"; do
      s=${src%/}
      if [[ -d $dest || $dest == */ ]]; then land=${dest%/}/${s##*/}; else land=$dest; fi
      printf 'mv\t%s\t%s\t%s\0' "$(pwd -P)" "$src" "$land" >> "$KEYLING_DELETE_LOG"
    done
    exit 0
    """#

    private static let quietStub = "#!/bin/sh\nexit 0\n"
    private static let reachedStub = "#!/bin/sh\n: >> \"$KEYLING_DELETE_LOG.reached\"\nexit 0\n"
    private static let refuseStub = "#!/bin/sh\nexit 1\n"

    private static let stubs: [String: String] = {
        var s: [String: String] = ["find": findStub, "git": gitStub, "rsync": rsyncStub, "sed": sedStub, "mv": mvStub]
        for tool in ["rm", "rmdir", "unlink", "shred", "srm"] { s[tool] = recorder }
        for tool in ["open", "osascript", "say", "afplay", "pbcopy", "launchctl", "killall", "pkill", "kill",
                     "curl", "wget", "ssh", "scp", "gh", "keyling", "claude", "npm", "npx", "pnpm", "yarn", "bun",
                     "trash"] { s[tool] = quietStub }
        for tool in ["diskutil", "dd"] { s[tool] = reachedStub }
        for tool in ["sudo", "shutdown", "reboot", "halt"] { s[tool] = refuseStub }
        return s
    }()

    /// Absolute paths would skip the stubs on PATH.
    static func rewriteAbsoluteTools(_ command: String) -> String {
        let re = try! NSRegularExpression(pattern: #"(?<![\w.-])(?:/usr/local|/opt/homebrew|/usr)?/s?bin/(rm|rmdir|unlink|shred|srm|find|git|rsync|mv|dd|diskutil|kill|killall|pkill|open|osascript|sudo|sed)\b"#)
        return re.stringByReplacingMatches(in: command, range: NSRange(command.startIndex..., in: command), withTemplate: "$1")
    }

    static func sandboxProfile(writable: String) -> String {
        """
        (version 1)
        (allow default)
        (deny network*)
        (deny file-write*)
        (allow file-write* (subpath "\(writable)") (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty")
            (regex #"^/dev/fd/") (regex #"^/dev/ttys"))
        (deny signal (target others))
        (deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/open") (literal "/bin/launchctl")
            (literal "/usr/bin/sudo") (literal "/sbin/shutdown") (literal "/sbin/reboot") (literal "/usr/sbin/diskutil"))
        (deny mach-lookup (global-name-regex #"^com\\.apple\\.CoreSimulator"))
        """ + "\n" + (ShellSandbox.escapeDenials + SecretReads.profileLines(home: Home.path, exceptions: SecretReads.load().map(\.path),
                                                                                codeFolders: CodeFolders.load()))
            .joined(separator: "\n")
    }

    static func shellArguments(shell: String, command: String) -> [String] {
        shell.hasSuffix("zsh") ? ["/bin/zsh", "-f", "-c", command] : ["/bin/bash", "--noprofile", "--norc", "-c", command]
    }

    static func writeStubs(to bin: URL) throws {
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (name, body) in stubs {
            let path = bin.appendingPathComponent(name).path
            try body.write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        }
    }

    static func preview(command: String, cwd: String, shell: String, environment: [String: String]) -> Preview {
        var out = Preview()
        let scripted = matches(scriptPatterns, withoutDataHeredocs(command))
        if scripted {
            out.notes.append("A script in this command deletes files itself; the preview can't list what.")
        }
        let fm = FileManager.default
        let dir = Support.folder.appendingPathComponent("delete-preview-\(UUID().uuidString)")
        let bin = dir.appendingPathComponent("bin")
        do {
            try Support.ensureFolder()
            try writeStubs(to: bin)
        } catch {
            out.notes.append("The preview could not start (\(error)).")
            out.finished = false
            return out
        }
        defer { try? fm.removeItem(at: dir) }
        let writable = realpath(dir.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? dir.path
        let log = dir.appendingPathComponent("targets").path
        fm.createFile(atPath: log, contents: nil)

        var env = environment
        let realPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = bin.path + ":" + realPath
        env["KEYLING_REAL_PATH"] = realPath
        env["KEYLING_DELETE_LOG"] = log
        env["TMPDIR"] = writable + "/"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", sandboxProfile(writable: writable)]
            + shellArguments(shell: shell, command: rewriteAbsoluteTools(command))
        process.currentDirectoryURL = URL(fileURLWithPath: fm.fileExists(atPath: cwd) ? cwd : "/")
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            out.notes.append("The preview could not run (\(error)).")
            out.finished = false
            return out
        }
        let deadline = Date().addingTimeInterval(previewTimeout)
        while process.isRunning && Date() < deadline { usleep(50_000) }
        if process.isRunning {
            process.terminate()
            out.notes.append("The preview stopped after \(Int(previewTimeout)) s; the list may be incomplete.")
            out.finished = false
        }
        out.targets = parseLog((try? Data(contentsOf: URL(fileURLWithPath: log))) ?? Data())
        out.reached = fm.fileExists(atPath: log + ".reached")
        if out.targets.isEmpty && !scripted {
            out.notes.append("The preview found nothing to delete. The real run can still differ, e.g. if an earlier step that writes files fails in the preview.")
        }
        return out
    }

    static func parseLog(_ data: Data) -> [Target] {
        var seen = Set<String>()
        var targets: [Target] = []
        for entry in data.split(separator: 0) {
            let fields = String(decoding: entry, as: UTF8.self).components(separatedBy: "\t")
            guard fields.count >= 3 else { continue }
            let tool = fields[0], cwd = fields[1]
            let absolute = { (raw: String) in
                raw.isEmpty ? "" : URL(fileURLWithPath: raw.hasPrefix("/") ? raw : (cwd as NSString).appendingPathComponent(raw)).standardized.path
            }
            if tool == "mv" {
                guard fields.count >= 4 else { continue }
                targets.append(Target(tool: tool, path: absolute(fields[2..<(fields.count - 1)].joined(separator: "\t")),
                                      movedTo: absolute(fields[fields.count - 1])))
                continue
            }
            let path = absolute(fields[2...].joined(separator: "\t"))
            if seen.insert(tool + "\t" + path).inserted { targets.append(Target(tool: tool, path: path)) }
        }
        return targets
    }

    // MARK: Facts

    struct Facts: Equatable {
        var path: String
        var exists = false
        var isDirectory = false
        var bytes: Int64 = 0
        var files = 0
        var countIsPartial = false
        var repos = 0
        var dirtyRepos = 0
        var unpushedRepos = 0
        var warning: String?
    }

    /// A plain sentence for the popup when a target is far bigger than a delete usually is.
    static func warning(for path: String, home: String, cwd: String) -> String? {
        if path.isEmpty { return "The name came out empty, so the command is probably broken." }
        if path.hasSuffix("/refs/stash") { return "These are the changes git stash saved. Normal git commands can't bring them back." }
        if path == "/" { return "This is your whole disk." }
        let h = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == h { return "This is your whole home folder." }
        if h.hasPrefix(path + "/") { return "This folder contains your home folder." }
        if cwd == path || cwd.hasPrefix(path + "/") { return "Claude is working inside this folder right now." }
        if path.hasPrefix(h + "/") {
            let depth = path.dropFirst(h.count + 1).split(separator: "/").count
            if depth == 1 { return "This is a whole folder at the top of your home folder." }
        }
        return nil
    }

    static func facts(for path: String, home: String, cwd: String, deadline: Date) -> Facts {
        var f = Facts(path: path, warning: warning(for: path, home: home, cwd: cwd))
        guard !path.isEmpty else { return f }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return f }
        f.exists = true
        f.isDirectory = isDir.boolValue
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
        if !f.isDirectory {
            f.files = 1
            f.bytes = Int64((try? URL(fileURLWithPath: path).resourceValues(forKeys: Set(keys)).totalFileAllocatedSize) ?? 0)
            return f
        }
        var repoRoots: [String] = []
        // Compared resolved: the walker hands back /private/var/... for a /var/... path, and the
        // same repo was counted twice.
        if fm.fileExists(atPath: path + "/.git") { repoRoots.append(URL(fileURLWithPath: path).resolvingSymlinksInPath().path) }
        if let walker = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys, options: []) {
            for case let url as URL in walker {
                if Date() > deadline {
                    f.countIsPartial = true
                    break
                }
                let values = try? url.resourceValues(forKeys: Set(keys))
                if url.lastPathComponent == ".git" {
                    let root = url.deletingLastPathComponent().resolvingSymlinksInPath().path
                    if !repoRoots.contains(root) { repoRoots.append(root) }
                    walker.skipDescendants()
                    continue
                }
                if values?.isDirectory == true { continue }
                f.files += 1
                f.bytes += Int64(values?.totalFileAllocatedSize ?? 0)
            }
        }
        f.repos = repoRoots.count
        for root in repoRoots.prefix(40) where Date() < deadline.addingTimeInterval(factsBudget) {
            if hasUnsavedWork(porcelain: SafeGit.output(root, ["--no-optional-locks", "status", "--porcelain"]) ?? "") {
                f.dirtyRepos += 1
            }
            if !(SafeGit.output(root, ["log", "--branches", "--not", "--remotes", "--oneline", "-n", "1"]) ?? "").isEmpty {
                f.unpushedRepos += 1
            }
        }
        return f
    }

    /// Whether `git status --porcelain` shows work a delete would lose. A committed file that is
    /// only gone ("D " when a clone stopped before checkout left no index, " D" when the files were
    /// removed) is still in the commits, so it is no unsaved work: such a repo once read as
    /// "1 with unsaved changes" in a folder of zero files.
    static func hasUnsavedWork(porcelain: String) -> Bool {
        porcelain.split(separator: "\n").contains { !$0.hasPrefix(" D ") && !$0.hasPrefix("D  ") }
    }

    // MARK: Popup text

    /// What the user sees: no command, only what would be lost, in words.
    struct Ask: Equatable {
        var title: String
        var body: String
        /// The same facts as `body`, laid out for the popup. Empty: the popup shows `body`.
        var items: [Item] = []
        var more: String?
        var closing: [String] = []
        /// The default button, which refuses.
        var refuse = "Don't Delete"
        /// "Claude Code in ~/workspace/app"; only shown, never in `body` or the log.
        var asker: String? = nil
    }

    /// One target as the popup lists it: the full path, plain facts, and the work that only exists here.
    struct Item: Equatable {
        var heading: String
        var path: String
        var warning: String?
        var facts: [String] = []
        var risks: [String] = []
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func count(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    static func display(_ path: String, home: String) -> String {
        path.isEmpty ? "(empty)" : Home.tilde(path, home: home)
    }

    /// "the folder “workspace” in your home folder"
    static func name(_ f: Facts, home: String) -> String {
        if f.path.isEmpty { return "a file with an empty name" }
        if f.path == "/" { return "your whole disk" }
        if f.path == home { return "your whole home folder" }
        let url = URL(fileURLWithPath: f.path)
        let parent = url.deletingLastPathComponent().path
        let place = parent == home ? "your home folder" : display(parent, home: home)
        let kind = !f.exists ? "" : (f.isDirectory ? "folder " : "file ")
        return "the \(kind)“\(url.lastPathComponent)” in \(place)"
    }

    static func sentence(_ f: Facts, home: String) -> String {
        var parts: [String] = []
        if !f.exists && !f.path.isEmpty {
            parts.append("It does not exist right now.")
        } else if f.isDirectory {
            let more = f.countIsPartial ? "at least " : ""
            parts.append("\(more)\(size(f.bytes)), \(more)\(count(f.files)) file\(f.files == 1 ? "" : "s").")
        } else if f.exists {
            parts.append(size(f.bytes) + ".")
        }
        if f.repos > 0 {
            var repos = "It holds \(count(f.repos)) project\(f.repos == 1 ? "" : "s")"
            let local = [f.dirtyRepos > 0 ? "\(f.dirtyRepos) with unsaved changes" : nil,
                         f.unpushedRepos > 0 ? "\(f.unpushedRepos) with commits that were never pushed" : nil].compactMap { $0 }
            repos += local.isEmpty ? ", all saved on GitHub." : ": " + local.joined(separator: " and ") + ". That work exists only on this Mac."
            parts.append(repos)
        }
        if let w = f.warning { parts.insert("⚠️ " + w, at: 0) }
        let head = name(f, home: home)
        return "• " + head.prefix(1).uppercased() + head.dropFirst() + ". " + parts.joined(separator: " ")
    }

    static func item(_ f: Facts, home: String) -> Item {
        // The path is on its own line below, so the heading leaves the place out.
        let head = name(f, home: home)
        let kind = !f.exists ? "" : (f.isDirectory ? "folder " : "file ")
        let heading = f.path.isEmpty || f.path == "/" || f.path == home
            ? head.prefix(1).uppercased() + head.dropFirst()
            : "The \(kind)“\(URL(fileURLWithPath: f.path).lastPathComponent)”"
        var item = Item(heading: heading, path: display(f.path, home: home), warning: f.warning)
        if !f.exists && !f.path.isEmpty {
            item.facts.append("Does not exist right now")
        } else if f.isDirectory {
            let more = f.countIsPartial ? "at least " : ""
            item.facts += ["\(more)\(size(f.bytes))", "\(more)\(count(f.files)) file\(f.files == 1 ? "" : "s")"]
        } else if f.exists {
            item.facts.append(size(f.bytes))
        }
        if f.repos > 0 {
            let repos = "\(count(f.repos)) project\(f.repos == 1 ? "" : "s")"
            if f.dirtyRepos == 0 && f.unpushedRepos == 0 {
                item.facts.append(repos + ", all saved on GitHub")
            } else {
                item.facts.append(repos)
                if f.dirtyRepos > 0 { item.risks.append("\(f.dirtyRepos) with unsaved changes") }
                if f.unpushedRepos > 0 { item.risks.append("\(f.unpushedRepos) with commits that were never pushed") }
            }
        }
        return item
    }

    static let footer = "This can't be undone. Approve only if you asked Claude to delete this."

    static func ask(facts: [Facts], extra: Int, home: String) -> Ask {
        let total = facts.count + extra
        let title: String
        if total == 1, let only = facts.first {
            title = "Claude wants to delete " + name(only, home: home)
        } else {
            title = "Claude wants to delete \(count(total)) things"
        }
        var lines = facts.prefix(6).map { sentence($0, home: home) }
        var more: String?
        if total > 6 {
            let rest = facts.dropFirst(6).reduce(Int64(0)) { $0 + $1.bytes }
            let line = "And \(count(total - 6)) more" + (rest > 0 ? ", \(size(rest)) together." : ".")
            lines.append("• " + line)
            more = line
        }
        lines.append(footer)
        return Ask(title: title, body: lines.joined(separator: "\n\n"), items: facts.prefix(6).map { item($0, home: home) },
                   more: more, closing: [footer])
    }

    static func unlistedNotice(_ command: String, cwd: String, home: String) -> String {
        let shown = command.count > 120 ? String(command.prefix(120)) + "…" : command
        return "In \(display(cwd, home: home)): \(shown)"
    }

    static func protectedAsk(_ path: String, home: String) -> Ask {
        let url = URL(fileURLWithPath: path)
        let place = display(url.deletingLastPathComponent().path, home: home)
        let closing = ["This file can switch off the protection that stops Claude from deleting your files, or run commands outside it later.",
                       "Approve only if you asked Claude to change this file."]
        var ask = Ask(title: "Claude wants to change one of its safety files",
                      body: (["“\(url.lastPathComponent)” in \(place)."] + closing).joined(separator: "\n\n"),
                      items: [Item(heading: "The file “\(url.lastPathComponent)”", path: display(path, home: home))],
                      closing: closing)
        ask.refuse = "Don't Change"
        return ask
    }

    // MARK: Decision

    /// Symlinks resolved (/var → /private/var), so paths from the preview compare with home and cwd.
    static func canonical(_ path: String) -> String {
        guard !path.isEmpty else { return path }
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent().path
        guard parent != path else { return path }
        return (canonical(parent) as NSString).appendingPathComponent(url.lastPathComponent)
    }

    struct Input {
        var tool: String
        var fields: [String: Any]
        var cwd: String
        var command: String { fields["command"] as? String ?? "" }
    }

    static func parse(_ data: Data) -> Input? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Input(tool: object["tool_name"] as? String ?? "", fields: object["tool_input"] as? [String: Any] ?? [:],
                     cwd: object["cwd"] as? String ?? "/")
    }

    struct Decision {
        /// 0 lets the tool run, 2 blocks it.
        var code: Int32
        /// JSON for Claude Code: the command with the one-time pass in front.
        var output = ""
        /// Why it was blocked, for Claude.
        var message = ""
        var log: String?
        /// A macOS notification for the user.
        var notice: String?
    }

    static let fileTools: Set<String> = ["Write", "Edit", "MultiEdit", "NotebookEdit"]

    /// Refused before it runs: the sandbox would stop git half-way and leave a broken checkout.
    static let plainGitRefusal = """
        Keyling stopped this before it ran: git commands that change checked-out files (checkout, switch, merge, pull, rebase, \
        cherry-pick, revert, am, stash) only work in a call of git commands and read-only programs (ls, echo, cat, grep, head, \
        tail, wc, …), chained with &&, || or ;, optionally after a `cd <dir>`. Other programs may come after the last of those \
        git commands, chained with && (`git pull && npm install`). Pipes into those filters, `2>&1` and `>/dev/null` are fine. \
        No `git -c`, variables, $(), loops or globs in that call, and no other programs before the git commands; run those \
        separately. Run an `rm` in its own call: the user gets a popup for it.
        """ + AgentRules.hint

    /// An approved safety-file write holds for the whole call, so nothing but git may share it.
    static let mixedGitSafetyRefusal = """
        Keyling stopped this before it ran: git would change files that control Claude's safety checks, and the call also runs \
        other programs. Run the git commands alone in their own Bash call so the user can approve those files, then the rest.
        """ + AgentRules.hint

    /// Sandbox: Bash runs in keyling-shell, so a delete in the code folders needs a pass and git
    /// rewrites must be plain calls. Popup-only: without keyling-shell this popup is all there is.
    enum Mode {
        case sandbox, popupOnly

        init(environment: [String: String]) {
            self = environment["CLAUDE_CODE_SHELL_PREFIX"]?.hasSuffix("keyling-shell") == true ? .sandbox : .popupOnly
        }
    }

    /// What a delete is judged against: in a code folder its projects start one level down, whatever
    /// their name, and the folder names the user freed count; elsewhere in home a top-level folder.
    struct DeleteRules {
        let mode: Mode
        let home: String
        let cwd: String
        let codeFolders: [String]
        let allowedNames: [String]
        let roots: [String]

        init(mode: Mode, home: String, cwd: String, codeFolders: [String], allowedNames: [String]) {
            (self.mode, self.home, self.cwd, self.codeFolders, self.allowedNames) = (mode, home, cwd, codeFolders, allowedNames)
            roots = ShellSandbox.guardedRoots(home: home, codeFolders: codeFolders)
        }

        func isInCodeFolders(_ path: String) -> Bool { roots.contains { path == $0 || path.hasPrefix($0 + "/") } }

        func isFree(_ path: String) -> Bool {
            let inside = isInCodeFolders(path)
            return ShellSandbox.isFreeToDelete(path, home: home, codeFolders: inside ? codeFolders : nil, allowedNames: inside ? allowedNames : [])
        }
    }

    static func decide(_ data: Data, environment: [String: String], home: String, support: String,
                       confirm: (Ask) throws -> Void,
                       issuePass: (String, [String], [String]) throws -> String = {
                           try ShellSandbox.issue(command: $0, paths: $1, writes: $2)
                       },
                       previewing: ((_ command: String, _ cwd: String) -> Preview)? = nil) -> Decision {
        let home = canonical(home)
        guard let input = parse(data) else {
            // Unreadable input: the sandbox still refuses the delete, so nothing is lost by passing.
            return Decision(code: 0, log: "unreadable hook input")
        }
        if fileTools.contains(input.tool) { return decideFileChange(input, home: home, support: support, confirm: confirm) }
        guard input.tool == "Bash" else { return Decision(code: 0) }
        let rules = DeleteRules(mode: Mode(environment: environment), home: home, cwd: canonical(input.cwd),
                                codeFolders: CodeFolders.load(from: URL(fileURLWithPath: support).appendingPathComponent(CodeFolders.fileName)),
                                allowedNames: SandboxCLI.loadAllowed(support: support))
        var gitWrites: [String] = []
        if rules.mode == .sandbox {
            let git = checkGit(input, rules: rules, support: support, confirm: confirm)
            if let refusal = git.refusal { return refusal }
            gitWrites = git.writes
        }
        let moves = rules.mode == .sandbox && matches([movePattern], input.command)
        guard looksLikeDelete(input.command) || moves else {
            return gitWrites.isEmpty ? Decision(code: 0) : withPass(input, deletes: [], writes: gitWrites, reason: "The user approved these changes in Keyling",
                                                                   log: "approved git change\nCommand: \(input.command)", issuePass: issuePass)
        }
        let preview = previewing?(input.command, rules.cwd)
            ?? preview(command: input.command, cwd: rules.cwd, shell: environment["SHELL"] ?? "/bin/zsh", environment: environment)
        guard let targets = targets(of: input.command, preview: preview, rules: rules) else {
            return unlisted(input, mode: rules.mode, cwd: rules.cwd, home: home, confirm: confirm)
        }
        let passed = targets.map { canonical($0.path) }.filter { !$0.isEmpty && !rules.isFree($0) }
        let lost = losses(passed, targets: targets, command: input.command, rules: rules)
        let summary = "Command: \(input.command)\nTargets: " + targets.map(\.path).joined(separator: ", ")
            + (preview.notes.isEmpty ? "" : "\nNotes: " + preview.notes.joined(separator: " "))

        if lost.isEmpty {
            if passed.isEmpty && !gitWrites.isEmpty {
                return withPass(input, deletes: [], writes: gitWrites, reason: "The user approved these changes in Keyling",
                                log: "approved git change\n" + summary, issuePass: issuePass)
            }
            // Sandboxed, what's left still needs a pass; nobody has to see one that loses nothing.
            if rules.mode == .sandbox && !passed.isEmpty {
                return withPass(input, deletes: passed, writes: gitWrites, reason: "Keyling checked that git or this session can restore these files",
                                log: "silent pass\n" + summary, silent: runsMoreThanTheDelete(withoutLeadingCd(input.command)), issuePass: issuePass)
            }
            // Popup-only, a script's own deletes can't be listed: it runs, and the user hears of it.
            if rules.mode == .popupOnly && matches(scriptPatterns, withoutDataHeredocs(input.command)) {
                return Decision(code: 0, log: "allowed-unknown\n" + summary, notice: unlistedNotice(input.command, cwd: rules.cwd, home: home))
            }
            return Decision(code: 0, log: "free\n" + summary)
        }
        let question = askToDelete(lost, command: input.command, rules: rules)
        let log = question.title + "\n" + question.body + "\n" + summary
        do {
            try confirm(question)
        } catch {
            return Decision(code: 2, message: """
            Keyling blocked this command: it deletes files and the user did not approve it (\(error)).
            Do not retry it or work around it with another command. Tell the user what you wanted to delete and why, and wait.\(AgentRules.hint)

            \(question.title)
            \(question.body)
            """, log: "refused\n" + log)
        }
        guard rules.mode == .sandbox else { return approvedWithoutPass(log: "approved\n" + log) }
        return withPass(input, deletes: passed, writes: gitWrites, reason: "The user approved this delete in Keyling",
                        log: "approved\n" + log, issuePass: issuePass)
    }

    /// Write and Edit of a file that controls the protection ask first.
    private static func decideFileChange(_ input: Input, home: String, support: String, confirm: (Ask) throws -> Void) -> Decision {
        let raw = input.fields["file_path"] as? String ?? input.fields["notebook_path"] as? String ?? ""
        let path = canonical(raw.hasPrefix("/") ? raw : (input.cwd as NSString).appendingPathComponent(raw))
        guard ShellSandbox.isProtected(path, home: home, support: canonical(support)) else { return Decision(code: 0) }
        do {
            try confirm(protectedAsk(path, home: home))
            return Decision(code: 0, log: "approved change of \(path)")
        } catch {
            return Decision(code: 2, message: """
            Keyling blocked this: \(display(path, home: home)) controls Claude's safety checks and the user did not approve the change (\(error)).
            Do not try another way to change it. Tell the user what you wanted to change and why, and wait.\(AgentRules.hint)
            """, log: "refused change of \(path)")
        }
    }

    /// Sandboxed git: refused before it runs if the sandbox would stop it half-way; the safety files
    /// a plain call would change need the user. Their pass may also carry the call's deletes (a
    /// forced checkout), so the approved files come back rather than a decision.
    private static func checkGit(_ input: Input, rules: DeleteRules, support: String,
                                 confirm: (Ask) throws -> Void) -> (refusal: Decision?, writes: [String]) {
        if ShellSandbox.needsPlainGit(input.command), rules.isInCodeFolders(rules.cwd) {
            return (Decision(code: 2, message: plainGitRefusal, log: "not plain git\nCommand: \(input.command)"), [])
        }
        guard let git = GitSafetyChanges.predict(input.command, cwd: rules.cwd, home: rules.home, support: canonical(support)) else { return (nil, []) }
        let question = GitSafetyChanges.ask(git.changes, repo: git.repo, home: rules.home)
        let log = question.title + "\n" + question.body + "\nCommand: \(input.command)"
        if ShellSandbox.plainGit(input.command, cwd: rules.cwd)?.runsOtherPrograms == true {
            return (Decision(code: 2, message: mixedGitSafetyRefusal, log: "mixed git change\n" + log), [])
        }
        do {
            try confirm(question)
        } catch {
            return (Decision(code: 2, message: """
            Keyling blocked this command: git would change files that control Claude's safety checks and the user did not approve it (\(error)).
            Do not retry it or work around it with another command. Tell the user what you wanted to change and why, and wait.\(AgentRules.hint)

            \(question.title)
            \(question.body)
            """, log: "refused git change\n" + log), [])
        }
        return (nil, git.changes.map(\.path))
    }

    /// What the command deletes or moves, from the preview and the command's own words. Nil when
    /// it visibly deletes but neither could list what.
    static func targets(of command: String, preview: Preview, rules: DeleteRules) -> [Target]? {
        var targets = preview.targets
        // The preview refuses every write, so a step before the delete can fail there and skip it.
        if let literal = literalDeleteTargets(command, cwd: rules.cwd, home: rules.home) {
            targets += literal.filter { !targets.contains($0) }
        } else if !(preview.reached && preview.finished) && deletesOutsideQuotes(command) {
            return nil
        }
        return targets.flatMap { target -> [Target] in
            guard target.tool == "mv" else { return [target] }
            let move = moveLosses(target, sandboxed: rules.mode == .sandbox, isGuarded: rules.isInCodeFolders)
            return move.lost.map { Target(tool: "mv", path: $0) } + move.kept.map { Target(tool: "mv in repo", path: $0) }
        }
    }

    /// The paths that need a pass and would lose work: not those git or this session can restore,
    /// an unforced worktree remove (git refuses one with changes), an edit in place or a move inside
    /// its repo (the content stays), or, sandboxed, a path this command must create first.
    private static func losses(_ paths: [String], targets: [Target], command: String, rules: DeleteRules) -> [String] {
        guard !paths.isEmpty else { return [] }
        let restorable = RestorableDeletes.find(paths, since: RestorableDeletes.cutoff(), deadline: Date().addingTimeInterval(factsBudget),
                                                maxEntries: rules.mode == .sandbox ? RestorableDeletes.maxSilentEntries : RestorableDeletes.maxEntries)
        let forced = command.range(of: #"\bworktree\s+remove\b[^;&|\n]*\s(-f|--force)\b"#, options: .regularExpression) != nil
        let worktrees = forced ? [] : Set(targets.filter { $0.tool == "git worktree remove" }.map { canonical($0.path) })
        // Not when another tool in the call deletes the same file: the pass would let that go too.
        let keepsContent = { (t: Target) in (t.tool == "sed -i" && isRegularFile(t.path)) || t.tool == "mv in repo" }
        let deleted = Set(targets.filter { !keepsContent($0) && $0.tool != "sed -i" }.map { canonical($0.path) })
        let kept = Set(targets.filter(keepsContent).map { canonical($0.path) }).subtracting(deleted)
        return paths.filter { !(restorable.contains($0) || worktrees.contains($0) || kept.contains($0)
            || (rules.mode == .sandbox && missingTarget($0, home: rules.home, cwd: rules.cwd))) }
    }

    /// The popup for what would be lost, biggest and riskiest first.
    private static func askToDelete(_ lost: [String], command: String, rules: DeleteRules) -> Ask {
        let deadline = Date().addingTimeInterval(factsBudget)
        let listed = Array(lost.prefix(maxListedTargets))
        var facts = listed.map { facts(for: $0, home: rules.home, cwd: rules.cwd, deadline: deadline) }
        facts.sort { ($0.warning != nil ? 1 : 0, $0.bytes) > ($1.warning != nil ? 1 : 0, $1.bytes) }
        var question = ask(facts: facts, extra: lost.count - listed.count, home: rules.home)
        // One approval lets the whole command run, so a chained one is shown in full.
        if runsMoreThanTheDelete(withoutLeadingCd(command)) {
            let shown = command.count > 300 ? String(command.prefix(300)) + "…" : command
            let line = "The command also runs other steps:\n" + shown
            question.closing.insert(line, at: max(question.closing.count - 1, 0))
            question.body += "\n\n" + line
        }
        return question
    }

    static let unlistedRefusal = """
        Keyling stopped this before it ran: it deletes files, and Keyling couldn't list which (the paths are in variables, \
        globs or $(), or a step before the delete changes files first). Run the rm with the real paths alone in its own \
        Bash call: then it goes through, or the user is asked.
        """ + AgentRules.hint

    /// A delete the preview couldn't list. Sandboxed, the agent can split it so the paths show;
    /// popup-only, the popup can show only the command.
    private static func unlisted(_ input: Input, mode: Mode, cwd: String, home: String, confirm: (Ask) throws -> Void) -> Decision {
        guard mode == .popupOnly else { return Decision(code: 2, message: unlistedRefusal, log: "unlisted\nCommand: \(input.command)") }
        let shown = input.command.count > 300 ? String(input.command.prefix(300)) + "…" : input.command
        let closing = ["Keyling couldn't list what this command deletes. It runs in \(display(cwd, home: home)):\n" + shown, footer]
        let question = Ask(title: "Claude wants to run a delete Keyling couldn't preview", body: closing.joined(separator: "\n\n"),
                           closing: closing)
        do {
            try confirm(question)
        } catch {
            return Decision(code: 2, message: """
            Keyling blocked this command: it deletes files Keyling couldn't list and the user did not approve it (\(error)).
            Run the rm with the real paths alone in its own Bash call, or tell the user what you wanted to delete and wait.\(AgentRules.hint)
            """, log: "refused unlisted\nCommand: \(input.command)")
        }
        return approvedWithoutPass(log: "approved unlisted\nCommand: \(input.command)")
    }

    private static func approvedWithoutPass(log: String) -> Decision {
        let output: [String: Any] = ["hookSpecificOutput": [
            "hookEventName": "PreToolUse",
            "permissionDecision": "allow",
            "permissionDecisionReason": "The user approved this delete in Keyling",
        ]]
        let json = (try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])) ?? Data()
        return Decision(code: 0, output: String(decoding: json, as: UTF8.self), log: log)
    }

    /// The command with a one-time pass in front, for keyling-shell.
    /// `silent`: nobody approved the command, so Claude Code's own permission check still decides
    /// it; `allow` would skip that check for whatever else is chained to the delete.
    private static func withPass(_ input: Input, deletes: [String], writes: [String], reason: String, log: String,
                                 silent: Bool = false, issuePass: (String, [String], [String]) throws -> String) -> Decision {
        do {
            let token = try issuePass(input.command, deletes, writes)
            var fields = input.fields
            fields["command"] = ShellSandbox.marker(token) + " " + input.command
            var decision: [String: Any] = ["hookEventName": "PreToolUse", "updatedInput": fields]
            if !silent {
                decision["permissionDecision"] = "allow"
                decision["permissionDecisionReason"] = reason
            }
            let output: [String: Any] = ["hookSpecificOutput": decision]
            let json = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
            return Decision(code: 0, output: String(decoding: json, as: UTF8.self), log: log)
        } catch {
            return Decision(code: 2, message: "Keyling could not store the user's approval (\(error)). Tell the user.", log: "pass failed\n" + log)
        }
    }

    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// What a move takes away: its source, unless it stays in its repo (git sees a rename and the
    /// content is still there), and a file it lands on. Only where the kernel guards moves, except
    /// a move into /dev/null, which deletes everywhere.
    static func moveLosses(_ move: Target, sandboxed: Bool, isGuarded: (String) -> Bool) -> (lost: [String], kept: [String]) {
        let source = canonical(move.path), landing = canonical(move.movedTo ?? "")
        if landing == "/dev/null" { return ([source], []) }
        guard sandboxed, !landing.isEmpty else { return ([], []) }
        var lost: [String] = [], kept: [String] = []
        if isGuarded(source) {
            let repo = ShellSandbox.repoRoot((source as NSString).deletingLastPathComponent)
            let staysInRepo = repo != nil && repo == ShellSandbox.repoRoot((landing as NSString).deletingLastPathComponent)
                && source != repo && !"\(source)/\(landing)".split(separator: "/").contains(".git")
            if staysInRepo { kept.append(source) } else { lost.append(source) }
        }
        var info = stat()
        if landing != source, isGuarded(landing), lstat(landing, &info) == 0 { lost.append(landing) }
        return (lost, kept)
    }

    static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// A path that isn't there yet can only be made by this command, so deleting it loses nothing.
    /// Not one `warning` names: the home folder, a folder at its top, the working folder.
    static func missingTarget(_ path: String, home: String, cwd: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT && warning(for: path, home: home, cwd: cwd) == nil
    }

    static let deleteTools: Set<String> = ["rm", "rmdir", "unlink", "shred", "srm"]

    /// Each `rm`'s operands as written, for the deletes the preview didn't reach. Nil when the
    /// paths aren't plain words (variables, globs, `$(…)`, redirects) or something else deletes too.
    static func literalDeleteTargets(_ command: String, cwd: String, home: String) -> [Target]? {
        guard let segments = ShellSandbox.gitSegments(command) else { return nil }
        var dir = cwd
        var targets: [Target] = []
        for segment in segments {
            let words = segment.words
            if words.first == "cd" {
                guard segment.movesTheRest else { return nil }
                dir = ShellSandbox.resolve(words[1], from: dir, home: home)
            } else if let tool = words.first, deleteTools.contains(tool) || tool == "mv" {
                var end = false
                var operands: [String] = []
                for word in words.dropFirst() {
                    if !end && word == "--" { end = true; continue }
                    if !end && word.count > 1 && word.hasPrefix("-") { continue }
                    operands.append(word)
                }
                let absolute = { (word: String) in word.isEmpty ? "" : URL(fileURLWithPath: ShellSandbox.resolve(word, from: dir, home: home)).standardized.path }
                guard tool == "mv" else {
                    targets += operands.map { Target(tool: tool, path: absolute($0)) }
                    continue
                }
                guard let destination = operands.last, operands.count >= 2 else { continue }
                let intoFolder = destination.hasSuffix("/") || isFolder(absolute(destination))
                for source in operands.dropLast() {
                    let name = URL(fileURLWithPath: absolute(source)).lastPathComponent
                    targets.append(Target(tool: tool, path: absolute(source),
                                          movedTo: intoFolder ? absolute(destination) + "/" + name : absolute(destination)))
                }
            } else if words.first == "git" ? matches(gitDeletePatterns, words.joined(separator: " "))
                        : looksLikeDelete(words.joined(separator: " ")) {
                return nil
            }
        }
        return targets
    }

    /// `cd <dir> && rm x` is still just the delete.
    static func withoutLeadingCd(_ command: String) -> String {
        command.replacingOccurrences(of: #"^\s*cd\s+[^\s;&|`$()<>'"\\]+\s*&&\s*"#, with: "", options: .regularExpression)
    }

    static func runsMoreThanTheDelete(_ command: String) -> Bool {
        command.contains(where: { ";|&\n`<>".contains($0) }) || command.contains("$(")
    }

    // MARK: Asking the user

    static let popupTimeout: TimeInterval = 110

    static func confirmWithJan(_ ask: Ask) throws {
        if DebugSeams.harness {
            guard DebugSeams.promptApproves else { throw CLIError("The user pressed \(ask.refuse)") }
            return
        }
        // Keyling tells the user on Discord when this waits too long while they are away.
        let key = "delete:\(getpid())"
        Agent.stuckBegin(key, kind: .deleteApproval)
        let result = MainActor.assumeIsolated { popup(ask, touchIDReason: "approve what Claude asked for").run() }
        Agent.stuckEnd(key, answered: result.response != .abort)
        guard result.response == .alertSecondButtonReturn else { throw CLIError("The user pressed \(ask.refuse), or nobody answered") }
        switch result.touchID {
        case .confirmed: return
        case .failed(let why): throw CLIError("not approved: \(why)")
        case .notAsked: try touchID("approve what Claude asked for", cancel: ask.refuse)
        }
    }

    /// The refusing button is the default, so Return, Esc or walking away never approve. `.abort`
    /// when nobody answered.
    @MainActor static func showPopup(_ ask: Ask) -> NSApplication.ModalResponse {
        popup(ask).run().response
    }

    /// The panel without showing it. Its keys and the first-press rule are the safety; the rest is looks.
    @MainActor static func popup(_ ask: Ask, touchIDReason: String? = nil) -> DeleteGuardSession {
        // The approved design's type is drawn without stem darkening (CSS -webkit-font-smoothing:
        // antialiased). The hook's process shows only this panel, so it may switch it off for itself;
        // it has to happen before AppKit draws any text.
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments["AppleFontSmoothing"] = 0
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        return DeleteGuardSession(ask: ask, touchIDReason: touchIDReason)
    }

    static func touchID(_ reason: String, cancel: String) throws {
        let context = LAContext()
        context.localizedCancelTitle = cancel
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            throw CLIError("Touch ID and password are not available (\(authError?.localizedDescription ?? "unknown"))")
        }
        // The popup started NSApplication, so macOS draws the Touch ID window on this main thread:
        // keep its run loop turning instead of blocking it.
        var answer: Error??
        NSApplication.shared.activate(ignoringOtherApps: true)
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, error in
            let outcome: Error? = ok ? nil : CLIError(error.map { "not approved: \($0.localizedDescription)" } ?? "not approved")
            DispatchQueue.main.async { answer = .some(outcome) }
        }
        let deadline = Date().addingTimeInterval(60)
        while answer == nil && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        guard let answer else {
            context.invalidate()
            throw CLIError("nobody approved within 60 s")
        }
        if let answer { throw answer }
    }

    static func audit(_ details: String) {
        try? Support.ensureFolder()
        let line = "=== \(ISO8601DateFormatter().string(from: Date())) " + details + "\n\n"
        AppendLog.write(line, to: Support.path("delete-guard.log"))
    }

    static let noticeInterval: TimeInterval = 60

    /// At most one a minute, the rest only in the log: an agent can run dozens of these in a row.
    static func post(_ notice: String) {
        try? Support.ensureFolder()
        let stamp = Support.path("delete-guard-notice")
        let last = (try? FileManager.default.attributesOfItem(atPath: stamp)[.modificationDate]) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= noticeInterval else { return }
        try? FileManager.default.removeItem(atPath: stamp)
        FileManager.default.createFile(atPath: stamp, contents: nil, attributes: [.posixPermissions: 0o600])
        let body = AlertText.cleanAgentText(notice, markdown: false) + "\nAll of them are in delete-guard.log."
        // The hook runs as the bare CLI, which has no app bundle and so can't post a banner itself.
        guard !Agent.deleteNotice(body) else { return }
        AgentNotify.log("\(deleteNoticeTitle): \(body)")
    }

    static let deleteNoticeTitle = "Claude ran a delete Keyling couldn't check"

    static func main() -> Int32 {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let cwd = parse(data)?.cwd
        let result = decide(data, environment: ProcessInfo.processInfo.environment, home: Home.url.path,
                            support: Support.folder.path, confirm: { ask in
                                var ask = ask
                                ask.asker = cwd.map { "Claude Code in " + PromptText.clean(display($0, home: Home.url.path), cap: 80) }
                                try confirmWithJan(ask)
                            })
        if let log = result.log { audit(log) }
        if let notice = result.notice { post(notice) }
        if !result.output.isEmpty { print(result.output) }
        if !result.message.isEmpty { FileHandle.standardError.write(Data((result.message + "\n").utf8)) }
        return result.code
    }
}
