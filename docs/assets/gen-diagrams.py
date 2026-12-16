"""Writes the diagrams in docs/assets/diagrams/: python3 docs/assets/gen-diagrams.py

Each part of Keyling gets a simple diagram and a detailed one, drawn in the app's own dark theme
(diagram_kit.py). Facts come from Sources/Keyling; keep them in step when the code changes.
The script fails when a text would run past its box, so a wider fallback font still fits.
"""

import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).parent))
from diagram_kit import (  # noqa: E402
    ACCENT, ACCENT2, ACCENT_TEXT, AMBER, FAINT, GREEN, MUTED, PERSON_PATH, RAISED, ROSE, SHIELD_PATH,
    SURFACE, TEXT, WELL, W, Canvas, arrow, badge, card, chip, field, glyph, hairline, keyhole,
    keyhole_distance, line, neutral_tile, outline, person_distance, rect, row_card, shield_distance,
    text_width, tile, tinted,
)

OUT = Path(__file__).parent / "diagrams"


def zone(cv, x, y, w, h, title, color=MUTED, tint=None, bar=ACCENT):
    cv.add(tinted(x, y, w, h, tint, 20, 0.05) if tint else rect(x, y, w, h, 20, SURFACE, 0.55, "#ffffff", 0.07))
    cv.eyebrow(x + 24, y + 36, title, color, bar, maxw=w - 48)


def centered_chip(cv, cx, y, label, color, size=15, h=30, mono=False, glyph_name=None, pad=13):
    w = 2 * pad + (22 if glyph_name else 0) + text_width(label, size, 600, mono)
    chip(cv, cx - w / 2, y, label, color, size, mono, h, glyph_name=glyph_name, pad=pad)


# Overview.

def overview():
    h = 760
    cv = Canvas("overview", h, "Keyling at a glance: between your AI agent and your Mac sit four guards. The shell sandbox "
                "and delete guard, the secrets proxy that adds real tokens, Watch, which looks for stealers and warns, and "
                "test logins that Keyling types into the app you test.", [(600, 430, 460, 0.32)])
    cv.add(field(keyhole_distance, 600, 380, 1.0, (300, 150, 900, 720), 560, opacity=0.4))
    cv.header("KEYLING AT A GLANCE", "Four guards between your AI agent and your Mac",
              "Your agent keeps working. Keyling decides what reaches your files, tokens and test apps.")

    top, bottom = 164, 712
    rows = [214 + i * 122 for i in range(4)]
    rh = 110
    centers = [y + rh / 2 for y in rows]

    ax, aw = 40, 240
    cv.add(card(ax, top, aw, bottom - top))
    cv.add(neutral_tile(ax + 20, top + 20, 40, "terminal"))
    cv.text(ax + 72, top + 38, "Your AI agent", 19, TEXT, 700, maxw=aw - 84)
    cv.text(ax + 72, top + 58, "Claude Code", 15, MUTED, maxw=aw - 84)
    for c, label, dashed in zip(centers, ["npm test, rm", "gh pr merge", "any program", "keyling fill"], [0, 0, 1, 0]):
        cv.add(rect(ax + 20, c - 17, aw - 40, 34, 17, RAISED, None, "#ffffff", 0.06))
        cv.mono(ax + 36, c + 5.5, label, 15, MUTED if dashed else TEXT, 500, maxw=aw - 72)

    fx, fw = 330, 540
    cv.add(tinted(fx, top, fw, bottom - top, ACCENT, 22, 0.07))
    cv.add(keyhole(fx + 30, top + 28, 0.085))
    cv.eyebrow(fx + 44, top + 36, "KEYLING", ACCENT_TEXT, None)
    gx, gw = fx + 22, fw - 44
    guards = [
        ("shield", ACCENT, "Shell sandbox and delete guard", "Every Bash call runs under sandbox-exec.",
         [("runs", GREEN), ("asks first", AMBER), ("refused", ROSE)]),
        ("key", ACCENT, "Secrets proxy", "The agent holds a stand-in; Keyling adds the token.",
         [("allowed", GREEN), ("Touch ID", AMBER), ("refused", ROSE)]),
        ("shieldcheck", GREEN, "Watch", "Looks for what stealers and worms do.",
         [("warns", AMBER), ("never blocks", None)]),
        ("person", ACCENT, "Test logins", "Types a stored test password into the app.",
         [("the agent gets “ok”", GREEN)]),
    ]
    for y, (icon, color, title, desc, chips) in zip(rows, guards):
        cv.add(card(gx, y, gw, rh, 14))
        cv.add(tile(gx + 18, y + 18, 46, color, icon))
        cv.text(gx + 80, y + 36, title, 20, TEXT, 700, maxw=gw - 96)
        cv.text(gx + 80, y + 60, desc, 16, MUTED, maxw=gw - 96)
        cx = gx + 80
        for label, c in chips:
            cx += chip(cv, cx, y + 72, label, c, 15, h=28, pad=11) + 8

    rx, rw = 900, 260
    cv.add(card(rx, top, rw, bottom - top))
    cv.add(neutral_tile(rx + 20, top + 20, 40, "cpu"))
    cv.text(rx + 72, top + 38, "Your Mac", 19, TEXT, 700, maxw=rw - 84)
    cv.text(rx + 72, top + 58, "and your APIs", 15, MUTED, maxw=rw - 84)
    targets = [("Your files", "~/.ssh, .env, home"), ("Your APIs", "GitHub, PostHog, Discord"),
               ("This Mac", "keychain, browsers"), ("Apps you test", "iOS, Android, Firefox")]
    for c, (title, sub) in zip(centers, targets):
        cv.add(row_card(rx + 16, c - 30, rw - 32, 60))
        cv.text(rx + 32, c - 4, title, 17, TEXT, 650, maxw=rw - 64)
        cv.text(rx + 32, c + 18, sub, 15, MUTED, maxw=rw - 64)

    for i, c in enumerate(centers):
        if i == 2:
            cv.add(line([(ax + aw, c), (gx - 2, c)], MUTED, 2, "2 6"))
            cv.add(line([(gx + gw + 2, c), (rx + 14, c)], MUTED, 2, "2 6"))
        else:
            cv.add(arrow([(ax + aw, c), (gx - 2, c)], ACCENT2, 2.2, 7))
            cv.add(arrow([(gx + gw, c), (rx + 14, c)], ACCENT2, 2.2, 7))
    cv.text(48, 742, "Solid: the call goes through Keyling. Dotted: Watch only looks.", 15, MUTED)
    return cv


# Secrets proxy.

def proxy_simple():
    h = 720
    cv = Canvas("proxy-simple", h, "Your AI agent holds only a stand-in. Keyling checks each request: gh pr view gets the real "
                "token added, gh pr merge needs Touch ID, gh repo delete is refused for agents. When you run gh yourself, "
                "a call agents are refused asks you for Touch ID instead. Real tokens stay sealed by the Secure Enclave.",
                [(600, 340, 330, 0.45)])
    cv.add(field(keyhole_distance, 600, 236, 0.62, (420, 150, 780, 580), 470, opacity=0.55))
    cv.header("SECRETS PROXY", "The agent holds a stand-in. Keyling adds the real token.")

    top, bottom = 168, 560
    sw = 260
    for x, icon, title, sub, label, color, note in (
        (40, "terminal", "Your AI agent", "Claude Code and its tools", "stand-in", ACCENT_TEXT, "not the real token"),
        (W - 40 - sw, "server", "Your APIs", "GitHub, PostHog, Discord", "real token", GREEN, "added per request"),
    ):
        cv.add(card(x, top, sw, bottom - top, 20))
        cv.add(neutral_tile(x + sw / 2 - 32, top + 30, 64, icon))
        cv.text(x + sw / 2, top + 134, title, 23, TEXT, 700, "middle", maxw=sw - 30)
        cv.text(x + sw / 2, top + 162, sub, 16, MUTED, anchor="middle", maxw=sw - 30)
        centered_chip(cv, x + sw / 2, top + 190, label, color, 17, 36, True, "key")
        cv.text(x + sw / 2, top + 262, note, 16, MUTED, anchor="middle", maxw=sw - 30)

    gx, gw = 530, 140
    cv.add(tinted(gx, top - 8, gw, bottom - top + 16, ACCENT, 28, 0.14))
    cv.add(keyhole(600, 228, 0.3))
    cv.text(600, 304, "Keyling", 21, TEXT, 750, "middle")
    lanes = [(380, "gh pr view", "ok", "token added", GREEN),
             (446, "gh pr merge", "touch", "after Touch ID", AMBER),
             (512, "gh repo delete", "no", "refused for agents", ROSE)]
    for y, command, kind, outcome, color in lanes:
        cv.add(line([(300, y), (gx - 16, y)], MUTED, 2, opacity=0.6))
        cv.mono(318, y - 11, command, 17, TEXT, 600, maxw=gx - 340)
        cv.add(badge(gx, y, kind, 16))
        cv.text(gx + gw + 18, y - 11, outcome, 18, color, 700, maxw=200)
        if kind == "no":
            cv.add(line([(gx + gw, y), (gx + gw + 70, y)], color, 2.4, "2 7"))
        else:
            cv.add(arrow([(gx + gw, y), (W - 40 - sw - 2, y)], color, 2.4, 8))

    by, bh = 590, 96
    half = (W - 80 - 20) / 2
    for i, (icon, color, title, sub) in enumerate((
        ("lock", ACCENT, "Sealed by the Secure Enclave", "One Touch ID opens a window: 15 idle min, 8 h at most."),
        ("person", AMBER, "When you run gh yourself", "A call agents are refused asks you for Touch ID instead."),
    )):
        x = 40 + i * (half + 20)
        cv.add(card(x, by, half, bh))
        cv.add(tile(x + 20, by + 24, 48, color, icon))
        cv.text(x + 84, by + 42, title, 18, TEXT, 700, maxw=half - 100)
        cv.text(x + 84, by + 68, sub, 16, MUTED, maxw=half - 100)
    return cv


def step_box(cv, x, y, w, h, n, title, color=ACCENT):
    cv.add(card(x, y, w, h, 14))
    cv.add(f'<circle cx="{x + 30}" cy="{y + 30}" r="14" fill="{color}" fill-opacity="0.18"/>')
    cv.text(x + 30, y + 35.5, str(n), 15, ACCENT_TEXT, 700, "middle")
    cv.text(x + 56, y + 36, title, 19, TEXT, 700, maxw=w - 70)


def proxy_detail():
    h = 1200
    cv = Canvas("proxy-detail", h, "One gh request in detail. Claude Code runs every Bash call in keyling-shell under "
                "sandbox-exec. keyling exec opens a session over agent.sock and starts the pinned gh with a stand-in. gh "
                "calls Keyling's local proxy, which checks the caller's pid, pinned cdhash and stand-in, applies the policy "
                "(allow, Touch ID or refuse), checks the unlock window, unseals the token with the Secure Enclave and sends "
                "the request upstream. A call Claude Code started is refused where your own call asks for Touch ID.",
                [(640, 560, 420, 0.3)])
    cv.add(field(keyhole_distance, 636, 470, 1.15, (400, 160, 870, 1160), 600, opacity=0.3))
    cv.header("SECRETS PROXY · IN DETAIL", "One gh request, from the agent to GitHub")

    lx, lw = 40, 330
    zone(cv, lx, 160, lw, 1000, "AGENT SIDE")
    bx, bw = lx + 22, lw - 44
    cv.add(card(bx, 214, bw, 56, 14))
    cv.text(bx + bw / 2, 249, "Claude Code", 19, TEXT, 700, "middle")
    cv.add(arrow([(bx + bw / 2, 270), (bx + bw / 2, 318)], MUTED, 2, 7))
    cv.text(bx + bw / 2 + 14, 300, "every Bash call", 15, MUTED)
    cv.add(rect(bx, 322, bw, 814, 16, ACCENT, 0.04, ACCENT2, 0.55, 1.6, "7 6"))
    cv.mono(bx + 20, 354, "keyling-shell", 18, TEXT, 700)
    cv.text(bx + 20, 378, "sandbox-exec, no way out", 15, MUTED, maxw=bw - 40)
    ix, iw = bx + 18, bw - 36
    cv.add(card(ix, 402, iw, 128, 14))
    cv.mono(ix + 18, 434, "keyling exec gh", 17, TEXT, 700, maxw=iw - 36)
    cv.para(ix + 18, 460, "Opens a session over agent.sock. Both ends check the other's signature.", 15, iw - 36)
    cv.add(arrow([(ix + iw / 2, 530), (ix + iw / 2, 582)], MUTED, 2, 7))
    cv.text(ix + iw / 2 + 12, 562, "execs once", 15, MUTED)
    cv.add(card(ix, 586, iw, 176, 14))
    cv.mono(ix + 18, 620, "gh", 20, TEXT, 700)
    cv.text(ix + 52, 620, "the pinned program", 15, MUTED, maxw=iw - 70)
    chip(cv, ix + 18, 640, "stand-in", ACCENT_TEXT, 16, True, 34, glyph_name="key")
    cv.para(ix + 18, 700, "A random 32-byte stand-in. The real token never enters gh.", 15, iw - 36)
    cv.eyebrow(ix, 806, "ALSO REFUSED HERE", MUTED, ROSE, maxw=iw)
    cv.para(ix, 834, "Reading ~/.ssh, ~/.config/gh and .env files, and writing Claude Code's settings or Keyling.", 15, iw)
    cv.para(ix, 924, "So the agent can neither read the token nor loosen the rules.", 15, iw, TEXT)

    mx, mw = 400, 470
    zone(cv, mx, 160, mw, 1000, "KEYLING AGENT \u00b7 TRUSTED", ACCENT_TEXT, ACCENT, None)
    sx, sw = mx + 22, mw - 44
    mid = sx + sw / 2
    step_box(cv, sx, 214, sw, 80, 1, "Local proxy")
    cv.mono(sx + 56, 276, "gh.sock, or 127.0.0.1:port", 15, MUTED, maxw=sw - 70)
    cv.add(arrow([(ix + iw, 674), (386, 674), (386, 254), (sx - 2, 254)], MUTED, 2, 7))

    cv.add(arrow([(mid, 294), (mid, 312)], ACCENT2, 2, 6))
    step_box(cv, sx, 314, sw, 196, 2, "Caller check, on every connection")
    checks = ["pid and pidversion from the kernel's audit token", "a live session with exactly one exec",
              "cdhash = the pinned program, not debugged", "the stand-in, compared in constant time"]
    for i, s in enumerate(checks):
        y = 392 + i * 32
        cv.add(glyph("check", sx + 24, y - 15, 18, GREEN, 2.4))
        cv.text(sx + 52, y, s, 15, TEXT, maxw=sw - 66)

    cv.add(arrow([(mid, 510), (mid, 526)], ACCENT2, 2, 6))
    step_box(cv, sx, 528, sw, 128, 3, "Policy")
    cv.para(sx + 56, 592, "Parsed strictly, then checked against the secret's allowlist. Who started gh: Claude Code "
            "(by code signature) or you.", 15, sw - 74)

    cy = 690
    outs = [(sx, 116, "allow", GREEN, "ok"), (sx + 132, 162, "Touch ID", AMBER, "touch"), (sx + 310, 116, "refuse", ROSE, "no")]
    for x, w, label, color, kind in outs:
        cv.add(line([(x + w / 2, 656), (x + w / 2, cy - 2)], color, 2, opacity=0.8))
        cv.add(rect(x, cy, w, 40, 20, color, 0.15, None))
        cv.add(badge(x + 21, cy + 20, kind, 12))
        cv.text(x + 40, cy + 26, label, 16, color, 700)
    cv.mono(sx + 310 + 58, cy + 66, "403", 16, ROSE, 600, "middle")
    cv.text(sx + 310 + 58, cy + 88, "nothing sent", 15, MUTED, anchor="middle")
    y4 = 804
    for x, w, _, color, _ in outs[:2]:
        cv.add(arrow([(x + w / 2, cy + 40), (x + w / 2, y4 - 2)], color, 2, 6))
    cv.text(sx + 132 + 81 + 10, cy + 64, "for this one call", 15, MUTED)

    step_box(cv, sx, y4, sw, 100, 4, "Unlock window")
    cv.para(sx + 56, y4 + 62, "Locked? Touch ID opens it: 15 idle min, 8 h at most, ends on screen lock.", 15,
            sw - 74, lh=20)
    cv.add(arrow([(mid, y4 + 100), (mid, 920)], ACCENT2, 2, 6))
    step_box(cv, sx, 922, sw, 100, 5, "Unseal the token")
    cv.para(sx + 56, 984, "Secure Enclave key; the policy is bound in as AES-GCM associated data.", 15, sw - 74, lh=20)
    cv.add(arrow([(mid, 1022), (mid, 1038)], ACCENT2, 2, 6))
    step_box(cv, sx, 1040, sw, 100, 6, "Send it upstream")
    cv.para(sx + 56, 1102, "TLS, to the host in the sealed record. No redirects; Set-Cookie stripped.", 15, sw - 74, lh=20)

    rx, rw = 900, 260
    zone(cv, rx, 160, rw, 590, "AGENT OR YOU")
    cv.para(rx + 22, 222, "The same call, by who started gh.", 15, rw - 44, TEXT)
    c1, c2 = rx + 182, rx + 230
    cv.text(c1, 272, "agent", 15, MUTED, 600, "middle")
    cv.text(c2, 272, "you", 15, MUTED, 600, "middle")
    rows = [("gh pr view", "ok", "ok"), ("gh pr merge", "touch", "touch"), ("release", "no", "touch"),
            ("repo delete", "no", "touch"), ("public repo", "no", "touch"), ("deploy key", "no", "touch"),
            ("hidden mutation", "no", "no")]
    for i, (label, a, b) in enumerate(rows):
        y = 306 + i * 44
        if i:
            cv.add(hairline(rx + 22, rx + rw - 16, y - 22))
        cv.mono(rx + 18, y + 5, label, 15, TEXT, 500, maxw=c1 - rx - 34)
        cv.add(badge(c1, y, a, 13))
        cv.add(badge(c2, y, b, 13))
    cv.para(rx + 22, 630, "“You” is anything Claude Code did not start. The prompt names the call: "
            "“delete the repository a/b”.", 15, rw - 44, lh=21)

    cv.add(card(rx, 790, rw, 160, 20))
    cv.eyebrow(rx + 24, 826, "LOGGED", MUTED)
    cv.para(rx + 24, 858, "proxy.log (0600): one line per request, no headers, query values or bodies.", 15, rw - 48, lh=21)

    cv.add(card(rx, 1030, rw, 130, 20))
    cv.eyebrow(rx + 24, 1066, "UPSTREAM", MUTED, GREEN)
    xx = rx + 22
    for name, row in (("GitHub", 0), ("PostHog", 0), ("Discord", 1), ("your APIs", 1)):
        if name == "Discord":
            xx = rx + 22
        xx += chip(cv, xx, 1082 + row * 36, name, None, 15, h=30, pad=10) + 8
    cv.add(arrow([(sx + sw, 1090), (rx - 2, 1090)], GREEN, 2.4, 7))
    return cv


# Shell sandbox.

def sandbox_simple():
    h = 610
    cv = Canvas("sandbox-simple", h, "Shell sandbox. Builds, tests, git and gh run as usual, and rebuildable folders can be "
                "deleted. Deletes in your home folder and git discards ask you first with Touch ID. Reading keys and .env "
                "files, changing agent settings and hooks, and running osascript, launchctl or sudo are refused.",
                [(600, 120, 520, 0.22)])
    cv.header("SHELL SANDBOX", "Every Bash call runs in keyling-shell under sandbox-exec")
    cols = [
        ("ok", "Runs as usual", GREEN, [
            ("", ["builds, tests, commits", "git checkout, pull, rebase", "gh, behind the secrets proxy"]),
            ("DELETES THAT PASS", ["node_modules, build, DerivedData", "caches and temp files"]),
        ]),
        ("touch", "Asks you first", AMBER, [
            ("", ["rm in your home folder,", "/Applications or /Volumes", "git restore, reset --hard"]),
            ("WITH TOUCH ID", ["that command, those paths, once"]),
            ("NO ANSWER IN 110 S", ["nothing is deleted"]),
        ]),
        ("no", "Refused", ROSE, [
            ("READ", ["~/.ssh keys, cloud logins, .env"]),
            ("WRITE", ["agent settings and hooks,", "shell startup, LaunchAgents"]),
            ("RUN", ["osascript, launchctl, sudo"]),
        ]),
    ]
    cw, gap, top, ch = 360, 20, 164, 372
    for i, (kind, title, color, groups) in enumerate(cols):
        x = 40 + i * (cw + gap)
        cv.add(tinted(x, top, cw, ch, color, 20, 0.07))
        cv.add(badge(x + 44, top + 46, kind, 22))
        cv.text(x + 80, top + 55, title, 24, color, 750, maxw=cw - 100)
        y = top + 112
        for label, items in groups:
            if label:
                cv.eyebrow(x + 28, y, label, color, None, maxw=cw - 56)
                y += 32
            for s in items:
                cv.text(x + 28, y, s, 18, TEXT, maxw=cw - 56)
                y += 29
            y += 18
    cv.text(48, 580, "A bare “Operation not permitted” in Bash is the sandbox. keyling rules names the allowed way.",
            16, MUTED, maxw=W - 96)
    return cv


def settings_rows(cv, x, y, w, rows, lh=34):
    for i, (name, value) in enumerate(rows):
        yy = y + i * lh
        if i:
            cv.add(hairline(x, x + w, yy - 23))
        cv.text(x, yy, name, 15, TEXT, 500, maxw=170)
        cv.text(x + w, yy, value, 15, MUTED, anchor="end", maxw=w - 170)
    return y + len(rows) * lh


def sandbox_detail():
    h = 1310
    cv = Canvas("sandbox-detail", h, "The sandbox profile in detail: which secret files cannot be read, what cannot be written, "
                "which programs cannot run and what cannot be deleted. Then the delete guard: a hook previews the delete, "
                "a popup asks you, Touch ID writes a one-time pass for exactly that command and those paths. Last, what "
                "runs outside the sandbox.", [(600, 140, 520, 0.2)])
    cv.header("SHELL SANDBOX · IN DETAIL", "What the profile refuses, and how an approved delete gets through")

    L, R, cw = 40, 610, 550
    cv.add(card(L, 160, cw, 300, 18))
    cv.eyebrow(L + 24, 196, "CAN'T READ · SECRET FILES", MUTED, ROSE)
    settings_rows(cv, L + 24, 236, cw - 48, [
        ("SSH private keys", "~/.ssh (config, known_hosts, .pub stay)"),
        ("Cloud and CLI logins", "~/.aws, ~/.config/gh, ~/.netrc"),
        ("Docker, Kubernetes", "~/.docker/config.json, ~/.kube/config"),
        ("More keys", "GnuPG, 1Password CLI, atuin, claude-mem"),
        (".env files", "in code folders, not .example, .sample"),
    ])
    cv.para(L + 24, 418, "Code folders: ~/workspace by default. Exceptions only in the app, with Touch ID: for good, "
            "1 h or 1 day.", 15, cw - 48, lh=20)

    cv.add(card(R, 160, cw, 300, 18))
    cv.eyebrow(R + 24, 196, "CAN'T WRITE · NO WAY OUT", MUTED, ROSE)
    settings_rows(cv, R + 24, 236, cw - 48, [
        ("Claude Code", "settings, hooks, ~/.claude.json"),
        ("Keyling", "the app, the CLI, its support folder"),
        ("Your shell", "startup files, ~/.gitconfig, ~/.ssh"),
        ("Runs later", "LaunchAgents, git hooks"),
        ("Your PATH", "the bin folders on it"),
    ])
    cv.para(R + 24, 418, "Overwriting a file is not a delete; repo files stay writable.", 15, cw - 48, lh=20)

    cv.add(card(L, 480, cw, 262, 18))
    cv.eyebrow(L + 24, 516, "CAN'T RUN", MUTED, ROSE)
    x, y = L + 24, 536
    for name in ["osascript", "open", "Apple events", "launchctl", "crontab", "at", "sudo", "screen", "tmux", "ssh to this Mac"]:
        wv = text_width(name, 15, 600, True) + 22
        if x + wv > L + cw - 24:
            x, y = L + 24, y + 38
        x += chip(cv, x, y, name, ROSE, 15, True, 30, pad=11) + 8
    cv.para(L + 24, 702, "Every child inherits the sandbox; nothing inside can start its own.", 15, cw - 48, lh=20)

    cv.add(card(R, 480, cw, 262, 18))
    cv.eyebrow(R + 24, 516, "CAN'T DELETE · HOME, /APPLICATIONS, /VOLUMES", MUTED, ROSE, maxw=cw - 48)
    cv.text(R + 24, 546, "Nothing unlinked or renamed, by any program. Except:", 15, TEXT, maxw=cw - 48)
    x, y = R + 24, 562
    for name in ["node_modules", "build", "DerivedData", "caches", "temp files", "renamed lockfiles", "SQLite journals",
                 "git bookkeeping"]:
        wv = text_width(name, 15, 600) + 22
        if x + wv > R + cw - 24:
            x, y = R + 24, y + 36
        x += chip(cv, x, y, name, GREEN, 15, False, 30, pad=11) + 8
    cv.para(R + 24, 688, "Plain git checkout, pull, rebase or stash may unlink tracked files in their repo; "
            "restore and reset --hard ask.", 15, cw - 48, lh=20)

    cv.eyebrow(48, 790, "DELETE GUARD", AMBER, AMBER)
    steps = [
        ("trash", MUTED, "Agent runs rm", "rm -r ~/old-app", "Keyling's hook sees it before it runs."),
        ("eye", MUTED, "Preview", None, "rm and friends become stubs, in a sandbox, for 15 s at most."),
        ("warn", MUTED, "Popup", None, "What goes, its size, work only on this Mac. No answer in 110 s means no."),
        ("touch", AMBER, "Touch ID", None, "You approve. Nothing is deleted without it."),
        ("key", GREEN, "One-time pass", None, "That command, those paths, for 120 s. Used once."),
    ]
    sg = 24
    sw = (W - 80 - 4 * sg) / 5
    for i, (icon, color, title, code, sub) in enumerate(steps):
        x = 40 + i * (sw + sg)
        cv.add(tinted(x, 808, sw, 214, color, 16, 0.1) if color != MUTED else card(x, 808, sw, 214, 16))
        cv.add(tile(x + 18, 826, 40, color if color != MUTED else ACCENT, icon))
        cv.text(x + 18, 892, title, 18, TEXT, 700, maxw=sw - 36)
        y = 918
        if code:
            cv.mono(x + 18, y, code, 15, TEXT, 500, maxw=sw - 36)
            y += 24
        cv.para(x + 18, y, sub, 15, sw - 36, lh=20)
        if i < 4:
            cv.add(arrow([(x + sw + 3, 903), (x + sw + sg - 3, 903)], AMBER, 2, 6))
    cv.add(card(40, 1038, W - 80, 58, 14))
    cv.add(glyph("terminal", 60, 1055, 24, ACCENT_TEXT))
    cv.text(96, 1073, "keyling-shell takes the pass and opens only those paths. No pass or a bad one: the strict profile. "
            "A broken profile runs nothing.", 15, TEXT, maxw=W - 160)

    cv.eyebrow(48, 1138, "OUTSIDE THE SANDBOX", MUTED)
    items = [("hook", "Your hooks", "Exact matches from your settings: zsh -f, a fixed PATH, no DYLD_* or NODE_OPTIONS."),
             ("server", "MCP servers", "From ~/.claude.json or a plugin. A repo's .mcp.json servers stay inside."),
             ("search", "Read, Grep, Glob", "Claude Code's own tools. Close them with permissions.deny rules.")]
    iw = (W - 80 - 2 * 20) / 3
    for i, (icon, title, sub) in enumerate(items):
        x = 40 + i * (iw + 20)
        cv.add(card(x, 1154, iw, 126, 14))
        cv.add(neutral_tile(x + 16, 1170, 36, icon, MUTED))
        cv.text(x + 64, 1186, title, 16, TEXT, 700, maxw=iw - 80)
        cv.para(x + 64, 1210, sub, 15, iw - 80, lh=20)
    return cv


# Watch.

CHECKS = ["Fake password windows", "Keychain grabbing", "New autostart entries", "Safety switches", "Secret scanners",
          "Browser cookie theft", "New apps using an unlock", "Keys saved in plain text", "Installers and Homebrew"]


def watch_simple():
    h = 680
    cv = Canvas("watch-simple", h, "Watch, in Keyling's menu bar app, looks for what stealers and worms do: fake password "
                "windows, keychain grabs, cookie theft, new autostart entries and dev-tool hooks, installers, safety "
                "switches and keys in plain text. When it sees one, the menu bar icon turns red and you get a "
                "notification. It warns; it never blocks.", [(640, 380, 260, 0.3, ROSE)])
    cv.add(field(shield_distance, 640, 360, 0.6, (520, 170, 760, 600), 360, ROSE, opacity=0.75))
    cv.add(outline(SHIELD_PATH, 640, 360, 0.6, ROSE, 0.8))
    cv.header("WATCH", "Watch looks for stealers and worms. It warns, never blocks.")

    lx, lw = 40, 470
    cv.add(card(lx, 164, lw, 460, 18))
    cv.text(lx + 24, 204, "All 9 checks on", 19, TEXT, 700)
    cv.text(lx + 186, 204, "each can be switched off", 15, MUTED, maxw=lw - 210)
    for i, name in enumerate(CHECKS):
        y = 250 + i * 40
        if i:
            cv.add(hairline(lx + 24, lx + lw - 24, y - 26))
        cv.add(f'<circle cx="{lx + 30}" cy="{y - 5.5}" r="4.5" fill="{GREEN}"/>')
        cv.text(lx + 46, y, name, 17, TEXT, 500, maxw=lw - 70)
    cv.add(arrow([(lx + lw + 2, 394), (556, 394)], MUTED, 2, 7))
    cw1 = 26 + text_width("warns", 15, 600)
    cw2 = 26 + text_width("never blocks", 15, 600)
    x0 = 640 - (cw1 + 8 + cw2) / 2
    chip(cv, x0, 594, "warns", AMBER, 15)
    chip(cv, x0 + cw1 + 8, 594, "never blocks", None, 15)
    cv.add(arrow([(724, 394), (788, 394)], ROSE, 2.2, 7))

    rx, rw = 790, 370
    cv.add(card(rx, 164, rw, 460, 18))
    cv.eyebrow(rx + 24, 200, "WHEN IT SEES ONE", MUTED, ROSE)
    items = [("menubar", ROSE, "The menu bar icon turns red", "until you open the Watch page"),
             ("bell", ROSE, "A notification", "says the kind of thing, never names"),
             ("person", GREEN, "“That was me”", "and it stays quiet next time"),
             ("sparkle", AMBER, "Ask Claude", "a second opinion, with no tools")]
    for i, (icon, color, title, sub) in enumerate(items):
        y = 226 + i * 96
        if i:
            cv.add(hairline(rx + 24, rx + rw - 24, y - 8))
        cv.add(tile(rx + 24, y + 12, 44, color, icon))
        cv.text(rx + 84, y + 32, title, 17, TEXT, 700, maxw=rw - 104)
        cv.text(rx + 84, y + 56, sub, 15, MUTED, maxw=rw - 104)
    cv.text(48, 664, "Catches off-the-shelf stealers and worms, not a targeted attack: it polls, and runs as you.", 15, MUTED)
    return cv


def watch_detail():
    h = 1312
    cv = Canvas("watch-detail", h, "Watch in detail. How often it looks: processes and windows every 2 seconds, shell startup "
                "files every 10 seconds, autostart and dev-tool hooks every 5 minutes, safety switches every 10 minutes, keys "
                "in plain text daily. The nine checks, with dev-tool hooks shown apart from autostart. Then what happens to a finding: the allowlist, the event log, a "
                "notification, the red menu bar icon and Ask Claude.", [(600, 130, 520, 0.18, ROSE)])
    cv.header("WATCH · IN DETAIL", "How Watch looks, and what happens to a finding")

    cv.add(card(40, 160, W - 80, 186, 18))
    cv.eyebrow(64, 196, "HOW OFTEN", MUTED)
    stops = [("2 s", "processes, windows,", "unlocks in use"), ("10 s", "shell startup", "files"),
             ("5 min", "autostart, crontab,", "dev-tool hooks"), ("10 min", "safety switches", "(and at launch)"),
             ("daily", "keys in plain text", "(offline trufflehog)")]
    xs = [150 + i * 225 for i in range(5)]
    cv.add(line([(xs[0], 232), (xs[-1], 232)], ACCENT, 2, opacity=0.35))
    for x, (when, a, b) in zip(xs, stops):
        cv.add(f'<circle cx="{x}" cy="232" r="7" fill="{SURFACE}" stroke="{ACCENT2}" stroke-width="2.4"/>')
        cv.mono(x, 268, when, 18, ACCENT_TEXT, 700, "middle")
        cv.text(x, 292, a, 15, TEXT, anchor="middle", maxw=210)
        cv.text(x, 312, b, 15, MUTED, anchor="middle", maxw=210)
    cv.text(W - 64, 196, "LaunchAgents: right away · extra scans when a watched script forks", 15, MUTED, anchor="end",
            maxw=700)

    cv.eyebrow(48, 384, "THE CHECKS", MUTED, ROSE)
    cv.text(W - 48, 384, "each can be switched off", 15, MUTED, anchor="end")
    checks = [
        ("warn", ROSE, "Fake password windows", "A password field in a window from a script runner, osascript or code "
         "Apple didn't sign. Also dscl -authonly."),
        ("key", ROSE, "Keychain grabbing", "security dumping, exporting or unlocking, or reading a browser's Safe "
         "Storage key. What you type is only logged."),
        ("globe", ROSE, "Browser cookie theft", "A program naming a browser's cookie or password files, unless it is "
         "that browser (by signature)."),
        ("power", ROSE, "New autostart entries", "LaunchAgents and LaunchDaemons, shell startup files and the crontab."),
        ("hook", ROSE, "Autostart: dev-tool hooks", "Claude Code hooks, plugins and MCP servers, editor tasks, git and ssh "
         "config, in each repo too."),
        ("download", ROSE, "Installers and Homebrew", "A download piped into a shell, new taps, and Homebrew tools that "
         "stop pointing into the Cellar."),
        ("toggle", ROSE, "Safety switches", "SIP, Gatekeeper or FileVault off, or Developer Mode on."),
        ("search", ROSE, "Secret scanners", "trufflehog, gitleaks and friends, which worms fetch to search your home "
         "folder for tokens."),
        ("log", ROSE, "Keys saved in plain text", "Claude Code chats, shell history, Downloads and .env files. Shows "
         "where, never the key."),
        ("lock", AMBER, "New apps using an unlock", "A note when another program uses a secret you unlocked."),
    ]
    cw, ch, gx, gy = 550, 108, 20, 12
    for i, (icon, color, title, sub) in enumerate(checks):
        x = 40 + (i % 2) * (cw + gx)
        y = 400 + (i // 2) * (ch + gy)
        cv.add(card(x, y, cw, ch, 14))
        cv.add(tile(x + 18, y + 18, 42, color, icon))
        cv.text(x + 76, y + 34, title, 17, TEXT, 700, maxw=cw - 96)
        cv.para(x + 76, y + 60, sub, 15, cw - 96, lh=21)

    fy = 1050
    cv.eyebrow(48, fy - 18, "A FINDING", MUTED, ROSE)
    flow = [("person", GREEN, "Allowlist", "“That was me” rules: exact program, arguments, keychain item or "
             "file hash."),
            ("log", ACCENT, "Event log", "Last 500, file 0600. Repeats within 10 min count as one. Tokens redacted."),
            ("bell", ROSE, "Notification", "Says only what kind of thing happened. Pause 1 h or until tomorrow."),
            ("menubar", ROSE, "Menu bar", "The icon turns red until you open the Watch page."),
            ("sparkle", AMBER, "Ask Claude", "Findings you pick, keys blanked. No tools, MCP or hooks; 60 s.")]
    sg = 24
    sw = (W - 80 - 4 * sg) / 5
    for i, (icon, color, title, sub) in enumerate(flow):
        x = 40 + i * (sw + sg)
        cv.add(card(x, fy, sw, 180, 16))
        cv.add(tile(x + 16, fy + 16, 38, color, icon))
        cv.text(x + 64, fy + 41, title, 17, TEXT, 700, maxw=sw - 74)
        cv.para(x + 16, fy + 80, sub, 15, sw - 32, lh=20)
        if i < 4:
            cv.add(arrow([(x + sw + 3, fy + 35), (x + sw + sg - 3, fy + 35)], MUTED, 2, 6))
    cv.text(48, 1268, "Serious alerts (fake prompts, keychain and cookie grabs, worm loaders) show even while banners "
            "are paused.", 15, MUTED, maxw=W - 96)
    cv.text(48, 1292, "Blind spots: it polls, so a command that lives milliseconds can slip; it sees arguments, not "
            "file opens.", 15, MUTED, maxw=W - 96)
    return cv


# Test logins.

def logins_simple():
    h = 680
    cv = Canvas("logins-simple", h, "Test logins. The agent runs keyling fill with a login's name and a target. Keyling "
                "reads the stored test password from your keychain and types it into the iOS Simulator window, types it "
                "with adb on Android, or types it into Firefox. The agent only gets back ok, never the password.",
                [(600, 380, 300, 0.4)])
    cv.add(field(person_distance, 600, 372, 0.62, (440, 170, 760, 620), 420, opacity=0.6))
    cv.add(outline(PERSON_PATH, 600, 372, 0.62, ACCENT2, 0.7))
    cv.header("TEST LOGINS", "The agent logs in to your app without seeing the password")

    lx, lw = 40, 360
    cv.add(card(lx, 164, lw, 440, 20))
    cv.add(neutral_tile(lx + 24, 188, 48, "terminal"))
    cv.text(lx + 88, 210, "Your AI agent", 21, TEXT, 700)
    cv.text(lx + 88, 234, "testing your app", 15, MUTED)
    cv.add(rect(lx + 24, 268, lw - 48, 86, 12, WELL, None, "#ffffff", 0.07))
    cv.mono(lx + 42, 302, "keyling fill demo", 16, TEXT, 600, maxw=lw - 84)
    cv.mono(lx + 42, 330, "  password --target ios", 16, TEXT, 600, maxw=lw - 84)
    cv.text(lx + 24, 400, "gets back", 15, MUTED)
    chip(cv, lx + 104, 380, "ok", GREEN, 16, True, 30)
    cv.text(lx + 24, 446, "never the value", 18, TEXT, 700)
    cv.para(lx + 24, 476, "Only logins with “Agents can fill” on. It starts off for prod logins and --no-agent.", 15, lw - 48)

    cv.add(arrow([(lx + lw + 2, 311), (520, 311)], ACCENT2, 2.4, 8))
    cv.add(arrow([(520, 392), (lx + lw + 4, 392)], GREEN, 2.2, 7, "5 6"))
    cv.text(600, 520, "Keyling", 21, TEXT, 750, "middle")
    centered_chip(cv, 600, 536, "login keychain", ACCENT_TEXT, glyph_name="lock")

    rx, rw = 800, 360
    targets = [("phone", "iOS Simulator", "typed by Keyling.app into that", "device's simulator window"),
               ("android", "Android", "typed with adb into one", "ready device"),
               ("globe", "Firefox", "typed into the page, only on", "the login's own servers")]
    for i, (icon, title, a, b) in enumerate(targets):
        y = 164 + i * 152
        cv.add(card(rx, y, rw, 136, 18))
        cv.add(tile(rx + 22, y + 24, 48, ACCENT, icon))
        cv.text(rx + 86, y + 50, title, 19, TEXT, 700, maxw=rw - 106)
        cv.text(rx + 86, y + 78, a, 15, MUTED, maxw=rw - 106)
        cv.text(rx + 86, y + 100, b, 15, MUTED, maxw=rw - 106)
        cv.add(arrow([(680, 372), (740, 372), (740, y + 68), (rx - 2, y + 68)], ACCENT2, 2.2, 7))
    cv.text(48, 652, "A fill keeps the password out of the agent's transcript. Code running as you can still look "
            "for it.", 15, MUTED, maxw=W - 96)
    return cv


def logins_detail():
    h = 1050
    cv = Canvas("logins-detail", h, "Test logins in detail. Each login is one item in your login keychain; listing reads only "
                "its metadata. A fill checks the login is allowed for agents and for that platform. iOS: typed by "
                "Keyling.app into the simulator window of that device, US keys, ASCII only. Android: adb signed by Google, one ready device, not on the lock "
                "screen. Firefox: a Mozilla-signed Firefox started by WebDriver, only on the login's servers, typed by "
                "Keyling.app. What code running as you can still read.", [(600, 120, 520, 0.2)])
    cv.header("TEST LOGINS · IN DETAIL", "Where a fill goes, and what each step checks")

    cw = 550
    cv.add(card(40, 160, cw, 200, 18))
    cv.add(tile(64, 182, 40, ACCENT, "lock"))
    cv.text(118, 208, "Stored", 19, TEXT, 700)
    y = 256
    for s in ["One item per login in your login keychain.",
              "Email, env, role and servers sit in an attribute, so keyling list never reads the password.",
              "Lookups are pinned to the login keychain."]:
        y = cv.bullet(64, y, s, 15, cw - 48, TEXT) + 8

    cv.add(card(610, 160, cw, 200, 18))
    cv.add(tile(634, 182, 40, GREEN, "shieldcheck"))
    cv.text(688, 208, "Before any fill", 19, TEXT, 700)
    for i, s in enumerate(["Is “Agents can fill” on? It starts off for prod and --no-agent.",
                           "Is it for this platform: web, mobile or both?",
                           "secrets.log gets one line per fill, never the value."]):
        cv.bullet(634, 256 + i * 30, s, 15, cw - 48, TEXT)

    cols = [
        ("phone", "iOS Simulator", "Keyling.app types it", [
            "Only Simulator or DeviceHub, signed by Apple",
            "Keyling.app reads the keychain and types; Accessibility is Keyling's",
            "One booted device, or the UDID given; its window is found by name",
            "Keys go to the simulator app only; they stop if another window comes forward",
            "No pasteboard, unless you fill from your own terminal"]),
        ("android", "Android", "adb shell, value on stdin", [
            "adb from the Android SDK or /opt/homebrew, never from PATH",
            "Signed by Google (team EQHXZ8M8AV), checked on every run",
            "Exactly one ready device, picked before the keychain is read",
            "Refused on the lock screen or notification shade",
            "ASCII only, typed by a script on stdin"]),
        ("globe", "Firefox", "Keyling.app types it", [
            "Only a Firefox started by WebDriver, signed by Mozilla (43AQ936H96)",
            "Keyling.app reads the keychain and types; Accessibility is Keyling's",
            "The page must be on one of the login's servers: https, or http on localhost",
            "evilexample.com is not example.com",
            "The focused field must be the right kind; the page is checked again every 8 characters"]),
    ]
    tw = (W - 80 - 2 * 20) / 3
    cv.eyebrow(48, 404, "WHERE IT TYPES", MUTED)
    for i, (icon, title, tool, rows) in enumerate(cols):
        x = 40 + i * (tw + 20)
        cv.add(card(x, 420, tw, 456, 18))
        cv.add(tile(x + 20, 442, 44, ACCENT, icon))
        cv.text(x + 78, 466, title, 19, TEXT, 700, maxw=tw - 96)
        cv.add(rect(x + 20, 500, tw - 40, 34, 10, WELL, None, "#ffffff", 0.07))
        cv.mono(x + 32, 523, tool, 15, ACCENT_TEXT, 500, maxw=tw - 64)
        y = 574
        for s in rows:
            cv.add(glyph("check", x + 18, y - 14, 18, GREEN, 2.4))
            y = cv.para(x + 46, y, s, 15, tw - 66, TEXT, lh=21) + 18

    cv.add(tinted(40, 900, W - 80, 116, ROSE, 18, 0.08))
    cv.add(tile(64, 920, 40, ROSE, "warn"))
    cv.text(118, 946, "Still readable by code that runs as you", 19, TEXT, 700)
    for i, s in enumerate(["the simulator pasteboard, until cleared", "the adb server on this Mac",
                           "the page's own field, once typed"]):
        x = 40 + i * (tw + 20)
        cv.bullet(x + 24, 990, s, 15, tw - 40, TEXT, dot_color=ROSE)
    return cv


def main():
    OUT.mkdir(exist_ok=True)
    for build in (overview, proxy_simple, proxy_detail, sandbox_simple, sandbox_detail, watch_simple, watch_detail,
                  logins_simple, logins_detail):
        cv = build()
        (OUT / f"{cv.name}.svg").write_text(cv.svg(), encoding="utf-8")


main()
