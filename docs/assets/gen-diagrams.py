"""Writes how-simple.svg and how-technical.svg next to this file: python3 docs/assets/gen-diagrams.py"""

import math
from pathlib import Path

OUT = Path(__file__).parent
ACCENT = "#4C8DFF"
ACCENT2 = "#5fb0ff"
GREEN = "#3ddc97"
ROSE = "#FF4D7A"
AMBER = "#FFB547"
INK = "#eceef1"
MUTED = "#a9b0bb"
FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Segoe UI', Helvetica, Arial, sans-serif"
MONO = "ui-monospace, 'SF Mono', SFMono-Regular, Menlo, Consolas, monospace"
KEYHOLE = "M21 32.6 32 142H-32L-21 32.6A62 62 0 1 1 21 32.6Z"


def dist(x, y):
    c = math.hypot(x, y + 38) - 62
    w = 18 + (y + 10) * 0.1
    qx = abs(x) - w
    qy = abs(y - 60) - 70
    b = math.hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0)
    return min(c, b)


def field(cx, cy, scale, step, x0, x1, y0, y1, fade, length_k=8.0):
    """Short dashes along the keyhole's contours (Keyling's line field), in art units mapped to the canvas."""
    e = 0.01
    buckets = {}
    i = math.floor((x0 - cx) / scale / step)
    while i * step <= (x1 - cx) / scale:
        j = math.floor((y0 - cy) / scale / step)
        while j * step <= (y1 - cy) / scale:
            x, y = i * step, j * step + 10
            j += 1
            d = dist(x, y)
            if d < 6:
                continue
            nx = dist(x + e, y) - dist(x - e, y)
            ny = dist(x, y + e) - dist(x, y - e)
            m = math.hypot(nx, ny) or 1
            tx, ty = -ny / m, nx / m
            near = math.exp(-d / 80)
            ln = length_k * (0.5 + 0.6 * near)
            op = (0.12 + 0.88 * near) * max(0.0, 1 - math.hypot(x, y) / fade) ** 1.25
            if op < 0.02:
                continue
            px, py = cx + x * scale, cy + y * scale
            if not (x0 <= px <= x1 and y0 <= py <= y1):
                continue
            k = round(op * 12) / 12
            buckets.setdefault(k, []).append((px - tx * ln * scale, py - ty * ln * scale, px + tx * ln * scale, py + ty * ln * scale))
        i += 1
    out = []
    for k in sorted(buckets):
        d = " ".join(f"M{a:.1f} {b:.1f}L{c:.1f} {dd:.1f}" for a, b, c, dd in buckets[k])
        out.append(f'<path d="{d}" opacity="{k:.2f}"/>')
    return "\n    ".join(out)


def keyhole(cx, cy, s, gid="hole"):
    return f'<path d="{KEYHOLE}" transform="translate({cx} {cy}) scale({s})" fill="url(#{gid})"/>'


def card_open(w, h, label, glows):
    stops = "".join(
        f"""
    <radialGradient id="glow{i}" gradientUnits="userSpaceOnUse" cx="{x}" cy="{y}" r="{r}">
      <stop offset="0" stop-color="{ACCENT}" stop-opacity="{a}"/>
      <stop offset="0.55" stop-color="{ACCENT}" stop-opacity="{a * 0.22:.3f}"/>
      <stop offset="1" stop-color="{ACCENT2}" stop-opacity="0"/>
    </radialGradient>"""
        for i, (x, y, r, a) in enumerate(glows)
    )
    fills = "".join(f'\n    <rect width="{w}" height="{h}" fill="url(#glow{i})"/>' for i in range(len(glows)))
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" role="img" aria-label="{label}">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#22262d"/>
      <stop offset="1" stop-color="#060708"/>
    </linearGradient>{stops}
    <linearGradient id="hole" gradientUnits="userSpaceOnUse" x1="-62" y1="-100" x2="-18.6" y2="142">
      <stop offset="0" stop-color="#c5dcff"/>
      <stop offset="0.45" stop-color="{ACCENT}"/>
      <stop offset="1" stop-color="{ACCENT2}"/>
    </linearGradient>
    <linearGradient id="gate" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="{ACCENT}" stop-opacity="0.22"/>
      <stop offset="1" stop-color="{ACCENT}" stop-opacity="0.06"/>
    </linearGradient>
    <clipPath id="card"><rect width="{w}" height="{h}" rx="24"/></clipPath>
  </defs>
  <g clip-path="url(#card)">
    <rect width="{w}" height="{h}" fill="url(#bg)"/>{fills}"""


def card_close(w, h):
    return f"""  </g>
  <rect x="0.75" y="0.75" width="{w - 1.5}" height="{h - 1.5}" rx="23.5" fill="none" stroke="#ffffff" stroke-opacity="0.08" stroke-width="1.5"/>
</svg>
"""


def text(x, y, s, size=20, fill=INK, weight=500, anchor="start", font=FONT, spacing=None):
    ls = f' letter-spacing="{spacing}"' if spacing is not None else ""
    return (f'<text x="{x}" y="{y}" fill="{fill}" font-family="{font}" font-size="{size}" '
            f'font-weight="{weight}" text-anchor="{anchor}"{ls}>{s}</text>')


def box(x, y, w, h, rx=16, fill="#ffffff", fop=0.05, stroke="#ffffff", sop=0.14, sw=1.5, dash=None):
    da = f' stroke-dasharray="{dash}"' if dash else ""
    return (f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" fill-opacity="{fop}" '
            f'stroke="{stroke}" stroke-opacity="{sop}" stroke-width="{sw}"{da}/>')


def head(x, y, direction, color, size=10):
    """A filled arrowhead with its tip at (x, y)."""
    dx, dy = {"r": (-1, 0), "l": (1, 0), "d": (0, -1), "u": (0, 1)}[direction]
    px, py = -dy, dx
    bx, by = x + dx * size * 1.4, y + dy * size * 1.4
    return (f'<path d="M{x} {y}L{bx + px * size * 0.75:.1f} {by + py * size * 0.75:.1f}'
            f'L{bx - px * size * 0.75:.1f} {by - py * size * 0.75:.1f}Z" fill="{color}"/>')


def line(points, color, width=3, dash=None, opacity=1):
    d = "M" + "L".join(f"{x} {y}" for x, y in points)
    da = f' stroke-dasharray="{dash}"' if dash else ""
    return (f'<path d="{d}" fill="none" stroke="{color}" stroke-width="{width}" stroke-opacity="{opacity}" '
            f'stroke-linecap="round" stroke-linejoin="round"{da}/>')


# Glyphs, drawn around a center point.

def robot(cx, cy, s=1.0):
    def p(v):
        return v * s
    return f"""<g transform="translate({cx} {cy})">
    <line x1="0" y1="{p(-58)}" x2="0" y2="{p(-40)}" stroke="{MUTED}" stroke-width="{p(4)}" stroke-linecap="round"/>
    <circle cx="0" cy="{p(-62)}" r="{p(6)}" fill="{ACCENT2}"/>
    <rect x="{p(-54)}" y="{p(-40)}" width="{p(108)}" height="{p(80)}" rx="{p(20)}" fill="#2a2f38" stroke="{MUTED}" stroke-opacity="0.6" stroke-width="{p(3)}"/>
    <rect x="{p(-40)}" y="{p(-26)}" width="{p(80)}" height="{p(52)}" rx="{p(10)}" fill="#0b0d10"/>
    <circle cx="{p(-17)}" cy="{p(-6)}" r="{p(7)}" fill="{ACCENT2}"/>
    <circle cx="{p(17)}" cy="{p(-6)}" r="{p(7)}" fill="{ACCENT2}"/>
    <path d="M{p(-12)} {p(12)}H{p(12)}" stroke="{ACCENT2}" stroke-width="{p(4)}" stroke-linecap="round"/>
    <rect x="{p(-64)}" y="{p(-12)}" width="{p(10)}" height="{p(26)}" rx="{p(4)}" fill="{MUTED}" fill-opacity="0.6"/>
    <rect x="{p(54)}" y="{p(-12)}" width="{p(10)}" height="{p(26)}" rx="{p(4)}" fill="{MUTED}" fill-opacity="0.6"/>
  </g>"""


def laptop(cx, cy, s=1.0):
    def p(v):
        return v * s
    return f"""<g transform="translate({cx} {cy})">
    <rect x="{p(-50)}" y="{p(-36)}" width="{p(100)}" height="{p(66)}" rx="{p(8)}" fill="#2a2f38" stroke="{MUTED}" stroke-opacity="0.6" stroke-width="{p(3)}"/>
    <rect x="{p(-40)}" y="{p(-27)}" width="{p(80)}" height="{p(48)}" rx="{p(3)}" fill="#0b0d10"/>
    <path d="M{p(-64)} {p(34)}H{p(64)}L{p(56)} {p(42)}H{p(-56)}Z" fill="{MUTED}" fill-opacity="0.7"/>
  </g>"""


def fingerprint(cx, cy, color, s=1.0):
    arcs = []
    for r in (4, 8, 12, 16):
        rr = r * s
        arcs.append(f'<path d="M{cx - rr:.1f} {cy + rr * 0.9:.1f}V{cy:.1f}A{rr:.1f} {rr:.1f} 0 0 1 {cx + rr:.1f} {cy:.1f}V{cy + rr * 0.6:.1f}" '
                    f'fill="none" stroke="{color}" stroke-width="{2.2 * s:.1f}" stroke-linecap="round"/>')
    return "\n    ".join(arcs)


def badge_x(cx, cy, r=17):
    k = r * 0.42
    return (f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="#2a0f17" stroke="{ROSE}" stroke-width="2.5"/>'
            f'<path d="M{cx - k} {cy - k}L{cx + k} {cy + k}M{cx + k} {cy - k}L{cx - k} {cy + k}" stroke="{ROSE}" stroke-width="3.5" stroke-linecap="round"/>')


def badge_warn(cx, cy, r=17):
    return (f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="#2a1f0c" stroke="{AMBER}" stroke-width="2.5"/>'
            f'<path d="M{cx} {cy - 8}V{cy + 2}" stroke="{AMBER}" stroke-width="3.5" stroke-linecap="round"/>'
            f'<circle cx="{cx}" cy="{cy + 8}" r="2.2" fill="{AMBER}"/>')


def badge_ok(cx, cy, r=17):
    return (f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="#0c2a1f" stroke="{GREEN}" stroke-width="2.5"/>'
            f'<path d="M{cx - 7} {cy + 1}L{cx - 2} {cy + 6}L{cx + 8} {cy - 6}" fill="none" stroke="{GREEN}" stroke-width="3.5" stroke-linecap="round" stroke-linejoin="round"/>')


def icon_app(x, y):
    return (f'<rect x="{x - 9}" y="{y - 15}" width="18" height="30" rx="4" fill="none" stroke="{MUTED}" stroke-width="2.4"/>'
            f'<path d="M{x - 3} {y + 10}H{x + 3}" stroke="{MUTED}" stroke-width="2.4" stroke-linecap="round"/>')


def icon_branch(x, y):
    return (f'<circle cx="{x - 7}" cy="{y - 11}" r="4" fill="none" stroke="{MUTED}" stroke-width="2.4"/>'
            f'<circle cx="{x - 7}" cy="{y + 11}" r="4" fill="none" stroke="{MUTED}" stroke-width="2.4"/>'
            f'<circle cx="{x + 8}" cy="{y - 5}" r="4" fill="none" stroke="{MUTED}" stroke-width="2.4"/>'
            f'<path d="M{x - 7} {y - 7}V{y + 7}M{x + 8} {y - 1}C{x + 8} {y + 6} {x - 7} {y + 2} {x - 7} {y + 7}" fill="none" stroke="{MUTED}" stroke-width="2.4"/>')


def icon_folder(x, y):
    return (f'<path d="M{x - 14} {y - 10}H{x - 4}L{x} {y - 6}H{x + 14}V{y + 11}H{x - 14}Z" fill="none" stroke="{MUTED}" '
            f'stroke-width="2.4" stroke-linejoin="round"/>')


def icon_key(x, y):
    return (f'<circle cx="{x - 7}" cy="{y}" r="7" fill="none" stroke="{MUTED}" stroke-width="2.4"/>'
            f'<path d="M{x} {y}H{x + 15}M{x + 10} {y}V{y + 6}M{x + 15} {y}V{y + 6}" fill="none" stroke="{MUTED}" stroke-width="2.4" stroke-linecap="round"/>')


def simple():
    w, h = 1280, 504
    gx = 640
    lanes = [
        # y, what the agent does, outcome, allowed, icon, Mac item
        (176, "logs into your test app", "never sees the password", True, icon_app, "Test app"),
        (240, "uses GitHub", "after your Touch ID", True, icon_branch, "GitHub"),
        (304, "deletes a folder", "asks you first", False, icon_folder, "Your files"),
        (368, "reads your SSH key", "blocked", False, icon_key, "SSH keys"),
        (432, "fakes a password prompt", "you are warned", None, icon_key, "Passwords"),
    ]
    parts = [card_open(w, h, "How Keyling works: your AI agent or malware asks, Keyling decides what reaches your Mac and warns you", [(gx, 230, 300, 0.5)])]
    parts.append(f'<g stroke="{ACCENT}" stroke-width="2.2" stroke-linecap="round" fill="none" opacity="0.55">\n    '
                 f'{field(gx, 168, 0.62, 30, 470, 810, 0, h, fade=520)}\n    </g>')

    parts.append(box(36, 36, 250, 432, rx=22))
    parts.append(robot(161, 168, 1.05))
    parts.append(text(161, 276, "Your AI agent", 28, weight=700, anchor="middle"))
    parts.append(text(161, 308, "or malware", 21, MUTED, anchor="middle"))

    parts.append(box(994, 36, 250, 432, rx=22))
    parts.append(laptop(1119, 78, 0.7))
    parts.append(text(1119, 132, "Your Mac", 28, weight=700, anchor="middle"))

    parts.append(box(gx - 72, 24, 144, 456, rx=30, fill="url(#gate)", fop=1, stroke=ACCENT, sop=0.55, sw=2))
    parts.append(keyhole(gx, 92, 0.42))
    parts.append(text(gx, 464, "Keyling", 24, weight=800, anchor="middle", spacing=-0.5))

    for y, action, outcome, ok, icon, item in lanes:
        parts.append(line([(286, y), (gx - 88, y)], "#c9d2df", 3, opacity=0.55))
        parts.append(text(304, y - 12, action, 21, INK, weight=600))
        if ok:
            parts.append(line([(gx + 72, y), (994 - 16, y)], GREEN, 3))
            parts.append(head(994 - 2, y, "r", GREEN, 9))
            parts.append(badge_ok(gx - 72, y))
            tx = gx + 92
            if "Touch ID" in outcome:
                parts.append(fingerprint(gx + 104, y - 22, GREEN, 0.75))
                tx = gx + 124
            parts.append(text(tx, y - 12, outcome, 21, GREEN, weight=600))
        elif ok is None:
            parts.append(badge_warn(gx - 72, y))
            parts.append(text(gx + 92, y + 7, outcome, 21, AMBER, weight=700))
        else:
            parts.append(badge_x(gx - 72, y))
            parts.append(text(gx + 92, y + 7, outcome, 21, ROSE, weight=700))
        dim = "" if ok else ' opacity="0.55"'
        parts.append(f'<g{dim}>{icon(1030, y)}{text(1056, y + 7, item, 21, INK if ok else MUTED, weight=600)}</g>')
        if ok is False:
            parts.append(f'<g opacity="0.9"><rect x="1196" y="{y - 6}" width="18" height="14" rx="3" fill="{ROSE}"/>'
                         f'<path d="M1199 {y - 6}V{y - 11}A6 6 0 0 1 1211 {y - 11}V{y - 6}" fill="none" stroke="{ROSE}" stroke-width="2.6"/></g>')

    parts.append(card_close(w, h))
    return "\n  ".join(parts)


def tbox(x, y, w, h, title, subs=(), accent=False, mono_title=False):
    out = [box(x, y, w, h, rx=14, fill=ACCENT if accent else "#ffffff", fop=0.10 if accent else 0.05,
               stroke=ACCENT if accent else "#ffffff", sop=0.6 if accent else 0.16, sw=2 if accent else 1.5)]
    lines = 1 + len(subs)
    top = y + h / 2 - (lines - 1) * 13 + 8
    out.append(text(x + w / 2, top, title, 23, INK, weight=700, anchor="middle", font=MONO if mono_title else FONT))
    for i, s in enumerate(subs):
        out.append(text(x + w / 2, top + 28 * (i + 1) - 2, s, 20, MUTED, anchor="middle"))
    return "\n  ".join(out)


def zone(x, y, w, h, title, color, op=0.035):
    return "\n  ".join([
        box(x, y, w, h, rx=20, fill=color, fop=op, stroke=color, sop=0.28),
        text(x + 22, y + 34, title, 20, color, weight=600, font=MONO, spacing=1.5),
    ])


def label(x, y, s, color=MUTED, anchor="middle", mono=False):
    return text(x, y, s, 20, color, weight=500, anchor=anchor, font=MONO if mono else FONT)


def technical():
    w, h = 1280, 640
    parts = [card_open(w, h, "Keyling, technical view: sandboxed agent side, trusted Keyling agent, outside world",
                       [(712, 330, 340, 0.42)])]
    parts.append(f'<g stroke="{ACCENT}" stroke-width="2.0" stroke-linecap="round" fill="none" opacity="0.4">\n    '
                 f'{field(712, 250, 0.7, 30, 548, 878, 70, 600, fade=480)}\n    </g>')

    parts.append(zone(24, 24, 488, 592, "AGENT SIDE · SANDBOXED", "#a9b0bb"))
    parts.append(zone(536, 24, 352, 592, "KEYLING · TRUSTED", ACCENT2, op=0.05))
    parts.append(zone(912, 24, 344, 592, "OUTSIDE WORLD", "#a9b0bb"))

    parts.append(tbox(48, 82, 200, 74, "Claude Code"))
    parts.append(tbox(300, 74, 188, 98, "Hooks", ["delete guard", "prompt check"]))
    parts.append(line([(248, 119), (288, 119)], "#c9d2df", 2.5))
    parts.append(head(298, 119, "r", "#c9d2df", 8))

    parts.append(line([(148, 156), (148, 218)], "#c9d2df", 2.5))
    parts.append(head(148, 226, "d", "#c9d2df", 8))
    parts.append(label(164, 198, "every Bash call", anchor="start"))

    parts.append(box(48, 228, 376, 300, rx=16, fill=ACCENT, fop=0.03, stroke=ACCENT2, sop=0.55, sw=2, dash="7 6"))
    parts.append(text(70, 262, "keyling-shell", 22, INK, weight=700, font=MONO))
    parts.append(text(262, 262, "sandbox-exec", 20, MUTED, font=MONO))
    parts.append(tbox(70, 284, 332, 92, "gh, PostHog, … CLIs", ["hold a stand-in, not the token"]))
    parts.append(tbox(70, 404, 332, 100, "keyling CLI", ["keyling fill, unlock, rules"], mono_title=True))

    ax0, ax1 = 560, 852
    parts.append(tbox(ax0, 74, ax1 - ax0, 86, "Keyling.app", ["menu bar, Watch"]))
    parts.append(line([(706, 160), (706, 214)], ACCENT2, 2.5, dash="2 7"))

    parts.append(box(ax0, 214, ax1 - ax0, 252, rx=16, fill=ACCENT, fop=0.12, stroke=ACCENT, sop=0.75, sw=2.2))
    parts.append(keyhole(608, 262, 0.2))
    parts.append(text(640, 266, "Keyling agent", 24, INK, weight=800))
    for i, s in enumerate(["serves only pinned programs", "proxy checks each request", "and adds the real token"]):
        parts.append(text(584, 320 + 30 * i, s, 20, "#c9d2df"))
    parts.append(text(584, 438, "holds the unlocked secrets", 20, MUTED))

    parts.append(tbox(ax0, 512, ax1 - ax0, 78, "Keychain + Touch ID", ["Secure Enclave"]))
    parts.append(line([(706, 476), (706, 502)], ACCENT2, 2.5))
    parts.append(head(706, 466, "u", ACCENT2, 7))
    parts.append(head(706, 512, "d", ACCENT2, 7))

    # sandbox -> agent
    parts.append(line([(402, 330), (548, 330)], "#c9d2df", 2.5))
    parts.append(head(558, 330, "r", "#c9d2df", 8))
    parts.append(label(480, 318, "stand-in"))
    parts.append(line([(414, 430), (548, 430)], ACCENT2, 2.5))
    parts.append(head(558, 430, "r", ACCENT2, 8))
    parts.append(head(404, 430, "l", ACCENT2, 8))
    parts.append(label(480, 418, "agent.sock", ACCENT2))

    # agent -> APIs
    parts.append(tbox(956, 196, 276, 130, "APIs", ["GitHub, PostHog,", "Discord, …"]))
    parts.append(line([(852, 262), (938, 262)], GREEN, 3))
    parts.append(head(954, 262, "r", GREEN, 9))
    parts.append(label(903, 250, "real token", GREEN))

    # keyling fill -> apps, under the trusted zone
    parts.append(tbox(956, 404, 276, 130, "Apps under test", ["Simulator, Android,", "Firefox"]))
    parts.append(line([(248, 504), (248, 604), (1094, 604), (1094, 546)], ACCENT2, 2.5))
    parts.append(head(1094, 536, "u", ACCENT2, 8))
    parts.append(label(264, 592, "keyling fill: types the login", ACCENT2, anchor="start"))

    parts.append(card_close(w, h))
    return "\n  ".join(parts)


(OUT / "how-simple.svg").write_text(simple() + "\n")
(OUT / "how-technical.svg").write_text(technical() + "\n")
