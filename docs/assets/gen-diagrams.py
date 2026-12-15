"""Writes how-simple.svg, how-technical.svg and how-sandbox.svg next to this file:
python3 docs/assets/gen-diagrams.py

The cards are dark on purpose: GitHub shows SVGs through <img>, so one self-contained dark card
reads the same on its light and dark themes. Sizes are in viewBox units for a 1280 wide card that
GitHub shows at about 800px, so 22 here is about 14px on screen.
"""

import math
from pathlib import Path

OUT = Path(__file__).parent
ACCENT = "#4C8DFF"
ACCENT2 = "#5fb0ff"
GREEN = "#3ddc97"
ROSE = "#FF4D7A"
AMBER = "#FFB547"
INK = "#eceef1"
SOFT = "#c9d2df"
MUTED = "#a9b0bb"
FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Segoe UI', Helvetica, Arial, sans-serif"
MONO = "ui-monospace, 'SF Mono', SFMono-Regular, Menlo, Consolas, monospace"
KEYHOLE = "M21 32.6 32 142H-32L-21 32.6A62 62 0 1 1 21 32.6Z"
W = 1280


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


def field_group(cx, cy, scale, x0, x1, y0, y1, fade, opacity):
    return (f'<g stroke="{ACCENT}" stroke-width="2.2" stroke-linecap="round" fill="none" opacity="{opacity}">\n    '
            f'{field(cx, cy, scale, 30, x0, x1, y0, y1, fade)}\n    </g>')


def keyhole(cx, cy, s):
    return f'<path d="{KEYHOLE}" transform="translate({cx} {cy}) scale({s})" fill="url(#hole)"/>'


def card_open(h, label, glows):
    stops = "".join(
        f"""
    <radialGradient id="glow{i}" gradientUnits="userSpaceOnUse" cx="{x}" cy="{y}" r="{r}">
      <stop offset="0" stop-color="{ACCENT}" stop-opacity="{a}"/>
      <stop offset="0.55" stop-color="{ACCENT}" stop-opacity="{a * 0.22:.3f}"/>
      <stop offset="1" stop-color="{ACCENT2}" stop-opacity="0"/>
    </radialGradient>"""
        for i, (x, y, r, a) in enumerate(glows)
    )
    fills = "".join(f'\n    <rect width="{W}" height="{h}" fill="url(#glow{i})"/>' for i in range(len(glows)))
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{h}" viewBox="0 0 {W} {h}" role="img" aria-label="{label}">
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
      <stop offset="0" stop-color="{ACCENT}" stop-opacity="0.24"/>
      <stop offset="1" stop-color="{ACCENT}" stop-opacity="0.08"/>
    </linearGradient>
    <clipPath id="card"><rect width="{W}" height="{h}" rx="24"/></clipPath>
  </defs>
  <g clip-path="url(#card)">
    <rect width="{W}" height="{h}" fill="url(#bg)"/>{fills}"""


def card_close(h):
    return f"""  </g>
  <rect x="0.75" y="0.75" width="{W - 1.5}" height="{h - 1.5}" rx="23.5" fill="none" stroke="#ffffff" stroke-opacity="0.08" stroke-width="1.5"/>
</svg>
"""


def text(x, y, s, size=22, fill=INK, weight=500, anchor="start", font=FONT, spacing=None):
    ls = f' letter-spacing="{spacing}"' if spacing is not None else ""
    return (f'<text x="{x}" y="{y}" fill="{fill}" font-family="{font}" font-size="{size}" '
            f'font-weight="{weight}" text-anchor="{anchor}"{ls}>{s}</text>')


def mono(x, y, s, size=22, fill=INK, weight=500, anchor="start", spacing=None):
    return text(x, y, s, size, fill, weight, anchor, MONO, spacing)


def eyebrow(x, y, s, color):
    return mono(x, y, s, 18, color, 600, spacing=2)


def heading(kicker, title):
    return eyebrow(56, 66, kicker, ACCENT2) + "\n  " + text(56, 108, title, 32, INK, 750, spacing=-0.4)


def box(x, y, w, h, rx=16, fill="#ffffff", fop=0.05, stroke="#ffffff", sop=0.14, sw=1.5, dash=None):
    da = f' stroke-dasharray="{dash}"' if dash else ""
    return (f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" fill-opacity="{fop}" '
            f'stroke="{stroke}" stroke-opacity="{sop}" stroke-width="{sw}"{da}/>')


def panel(x, y, w, h):
    return box(x, y, w, h, rx=14, fop=0.06, sop=0.18)


def tinted(x, y, w, h, color, rx=14, fop=0.10, sop=0.6, sw=1.8):
    return box(x, y, w, h, rx, color, fop, color, sop, sw)


def zone(x, y, w, h, title, color, fop=0.035, sop=0.28):
    return box(x, y, w, h, rx=20, fill=color, fop=fop, stroke=color, sop=sop) + "\n  " + eyebrow(x + 24, y + 34, title, color)


def head(x, y, direction, color, size=9):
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


def arrow(points, color, direction, width=3, size=9):
    """A line whose last point is the arrow tip; the line stops short so the head stays sharp."""
    x, y = points[-1]
    dx, dy = {"r": (-1, 0), "l": (1, 0), "d": (0, -1), "u": (0, 1)}[direction]
    stem = points[:-1] + [(x + dx * size * 1.2, y + dy * size * 1.2)]
    return line(stem, color, width) + head(x, y, direction, color, size)


# Glyphs, drawn around a center point.

def robot(cx, cy, s=1.0):
    def p(v):
        return round(v * s, 1)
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


def servers(cx, cy):
    out = [f'<g transform="translate({cx} {cy})">']
    for i, y in enumerate((-46, -14, 18)):
        out.append(f'<rect x="-58" y="{y}" width="116" height="28" rx="8" fill="#2a2f38" stroke="{MUTED}" stroke-opacity="0.6" stroke-width="2.5"/>')
        out.append(f'<circle cx="-40" cy="{y + 14}" r="4.5" fill="{GREEN if i == 0 else ACCENT2}"/>')
        out.append(f'<path d="M-24 {y + 14}H36" stroke="{MUTED}" stroke-opacity="0.5" stroke-width="3" stroke-linecap="round"/>')
    out.append("</g>")
    return "\n    ".join(out)


def fingerprint(cx, cy, color, s=1.0):
    arcs = []
    for r in (4, 8, 12, 16):
        rr = r * s
        arcs.append(f'<path d="M{cx - rr:.1f} {cy + rr * 0.9:.1f}V{cy:.1f}A{rr:.1f} {rr:.1f} 0 0 1 {cx + rr:.1f} {cy:.1f}V{cy + rr * 0.6:.1f}" '
                    f'fill="none" stroke="{color}" stroke-width="{2.2 * s:.1f}" stroke-linecap="round"/>')
    return "".join(arcs)


def badge(kind, cx, cy, r=18):
    """ok / touch / no, the three outcomes, as a ringed icon."""
    color, bg = {"ok": (GREEN, "#0c2a1f"), "touch": (AMBER, "#2a1f0c"), "no": (ROSE, "#2a0f17")}[kind]
    ring = f'<circle cx="{cx}" cy="{cy}" r="{r}" fill="{bg}" stroke="{color}" stroke-width="2.5"/>'
    if kind == "ok":
        k = r / 18
        return ring + (f'<path d="M{cx - 7 * k:.1f} {cy + 1 * k:.1f}L{cx - 2 * k:.1f} {cy + 6 * k:.1f}L{cx + 8 * k:.1f} {cy - 6 * k:.1f}" '
                       f'fill="none" stroke="{color}" stroke-width="3.2" stroke-linecap="round" stroke-linejoin="round"/>')
    if kind == "touch":
        return ring + fingerprint(cx, cy - 1, color, 0.62 * r / 18)
    k = r * 0.38
    return ring + (f'<path d="M{cx - k:.1f} {cy - k:.1f}L{cx + k:.1f} {cy + k:.1f}M{cx + k:.1f} {cy - k:.1f}L{cx - k:.1f} {cy + k:.1f}" '
                   f'stroke="{color}" stroke-width="3.2" stroke-linecap="round"/>')


def lock(x, y, color, s=1.0):
    return (f'<rect x="{x - 9 * s:.1f}" y="{y - 2 * s:.1f}" width="{18 * s:.1f}" height="{15 * s:.1f}" rx="{3 * s:.1f}" fill="{color}"/>'
            f'<path d="M{x - 5.5 * s:.1f} {y - 2 * s:.1f}V{y - 7 * s:.1f}A{5.5 * s:.1f} {5.5 * s:.1f} 0 0 1 {x + 5.5 * s:.1f} {y - 7 * s:.1f}V{y - 2 * s:.1f}" '
            f'fill="none" stroke="{color}" stroke-width="{2.6 * s:.1f}"/>')


def key(x, y, color):
    return (f'<circle cx="{x - 7}" cy="{y}" r="6.5" fill="none" stroke="{color}" stroke-width="2.6"/>'
            f'<path d="M{x - 0.5} {y}H{x + 15}M{x + 10} {y}V{y + 6}M{x + 15} {y}V{y + 6}" fill="none" stroke="{color}" stroke-width="2.6" stroke-linecap="round"/>')


def eye(x, y, color):
    return (f'<path d="M{x - 15} {y}Q{x} {y - 14} {x + 15} {y}Q{x} {y + 14} {x - 15} {y}Z" fill="none" stroke="{color}" stroke-width="2.6" stroke-linejoin="round"/>'
            f'<circle cx="{x}" cy="{y}" r="4.5" fill="{color}"/>')


def key_chip(x, y, w, h, label, color, size=21):
    """A pill with a key and a monospaced label, the pair centered."""
    label_w = len(label) * size * 0.6
    start = x + (w - 30 - label_w) / 2
    return "".join([
        tinted(x, y, w, h, color, rx=h / 2, fop=0.12, sop=0.55, sw=1.5),
        key(start + 8, y + h / 2, color),
        mono(start + 32, y + h / 2 + size * 0.35, label, size, color, 600),
    ])


# 1. At a glance: agent -> Keyling -> APIs.

def simple():
    h = 640
    gx, gate_x, gate_w = 640, 556, 168
    top, bottom = 152, 508
    left_x, side_w = 36, 270
    right_x = W - 36 - side_w
    parts = [card_open(h, "Your AI agent holds only a stand-in. Keyling checks each request, adds the real token "
                          "for allowed calls, asks for Touch ID before risky ones such as a merge, and refuses dangerous ones.",
                       [(gx, 300, 300, 0.48)])]
    parts.append(field_group(gx, 205, 0.6, 400, 880, 130, h, 460, 0.5))
    parts.append(heading("HOW KEYLING WORKS", "Your agent asks. Keyling decides. The agent never sees the token."))

    for x, glyph, title, sub, chip_label, chip_color, note in (
        (left_x, robot(left_x + side_w / 2, 236, 0.92), "Your AI agent", "Claude Code and its tools", "stand-in", ACCENT2, "not the real token"),
        (right_x, servers(right_x + side_w / 2, 236), "Your APIs", "GitHub, PostHog, Discord", "real token", GREEN, "added per request"),
    ):
        parts.append(box(x, top, side_w, bottom - top, rx=22))
        parts.append(glyph)
        parts.append(text(x + side_w / 2, 334, title, 28, weight=750, anchor="middle"))
        parts.append(text(x + side_w / 2, 366, sub, 20, MUTED, anchor="middle"))
        parts.append(key_chip(x + 40, 400, side_w - 80, 46, chip_label, chip_color))
        parts.append(text(x + side_w / 2, 482, note, 20, MUTED, anchor="middle"))

    parts.append(box(gate_x, top - 12, gate_w, bottom - top + 24, rx=30, fill="url(#gate)", fop=1, stroke=ACCENT, sop=0.6, sw=2))
    parts.append(keyhole(gx, 214, 0.36))
    parts.append(text(gx, 296, "Keyling", 26, weight=800, anchor="middle", spacing=-0.5))

    lanes = [
        (356, "gh pr view", "ok", "token added", GREEN),
        (416, "gh pr merge", "touch", "after Touch ID", AMBER),
        (476, "gh repo delete", "no", "refused", ROSE),
    ]
    lx0 = left_x + side_w
    ox = gate_x + gate_w
    for y, command, kind, outcome, color in lanes:
        parts.append(line([(lx0, y), (gate_x - 20, y)], SOFT, 2.5, opacity=0.6))
        parts.append(mono(lx0 + 22, y - 13, command, 22, INK, 600))
        parts.append(badge(kind, gate_x, y))
        parts.append(text(ox + 22, y - 13, outcome, 22, color, 700))
        if kind == "no":
            parts.append(line([(ox, y), (ox + 60, y)], color, 3, dash="2 8"))
        else:
            parts.append(arrow([(ox, y), (right_x - 4, y)], color, "r", 3))

    vy, vw = 556, 580
    parts.append(line([(gx, bottom + 12), (gx, vy)], ACCENT2, 2.5, dash="2 7"))
    parts.append(tinted(gx - vw / 2, vy, vw, 56, ACCENT, rx=28, fop=0.10, sop=0.5, sw=1.5))
    parts.append(lock(gx - vw / 2 + 36, vy + 28, ACCENT2, 1.1))
    parts.append(text(gx - vw / 2 + 62, vy + 36, "Real tokens stay sealed by the Secure Enclave", 21, SOFT, 600))

    parts.append(card_close(h))
    return "\n  ".join(parts)


# 2. Technical: the request path, plus Watch and the updater beside it.

def step(x, y, w, h, n, title, sub, sub_mono=False):
    return "".join([
        panel(x, y, w, h),
        f'<circle cx="{x + 30}" cy="{y + h / 2}" r="15" fill="{ACCENT}" fill-opacity="0.25" stroke="{ACCENT2}" stroke-width="2"/>',
        text(x + 30, y + h / 2 + 6, str(n), 17, INK, 700, "middle"),
        text(x + 60, y + 31, title, 23, INK, 700),
        (mono if sub_mono else text)(x + 60, y + 59, sub, 19 if sub_mono else 20, MUTED, 500),
    ])


def tbox(x, y, w, h, title, subs=(), title_mono=False, title_size=23):
    out = [panel(x, y, w, h)]
    top = y + h / 2 - len(subs) * 13 + 8
    out.append(text(x + w / 2, top, title, title_size, INK, 700, "middle", MONO if title_mono else FONT))
    for i, s in enumerate(subs):
        out.append(text(x + w / 2, top + 28 * (i + 1), s, 20, MUTED, 500, "middle"))
    return "".join(out)


def technical():
    h = 800
    parts = [card_open(h, "Technical view. Claude Code runs every Bash call in keyling-shell under sandbox-exec. keyling exec starts the "
                          "pinned gh with a stand-in. gh sends its request to Keyling's local proxy, which checks the caller, applies the "
                          "API policy (allow, Touch ID, or deny), unseals the token from the Secure Enclave and sends the request upstream "
                          "with the real token. Beside it, Watch warns about stealer behaviour and the updater installs only signed releases.",
                       [(640, 430, 360, 0.36)])]
    parts.append(field_group(640, 330, 0.75, 424, 856, 150, 780, 520, 0.35))
    parts.append(heading("HOW IT FITS TOGETHER", "One gh request, from the agent to GitHub"))

    # Left: the agent, sandboxed.
    parts.append(zone(32, 140, 364, 632, "AGENT SIDE", MUTED))
    bx, bw = 56, 316
    parts.append(tbox(bx, 204, bw, 64, "Claude Code", title_size=24))
    parts.append(arrow([(bx + bw / 2, 268), (bx + bw / 2, 314)], SOFT, "d", 2.5, 8))
    parts.append(text(bx + bw / 2 + 16, 298, "every Bash call", 20, MUTED))
    parts.append(box(bx, 318, bw, 430, rx=16, fill=ACCENT, fop=0.04, stroke=ACCENT2, sop=0.6, sw=2, dash="8 6"))
    parts.append(mono(bx + 22, 354, "keyling-shell", 22, INK, 700))
    parts.append(mono(bx + 22, 382, "sandbox-exec, no way out", 19, MUTED))
    ix, iw = bx + 22, bw - 44
    parts.append(tbox(ix, 402, iw, 112, "keyling exec gh", ["opens a session", "over agent.sock"], title_mono=True, title_size=22))
    parts.append(arrow([(ix + iw / 2, 514), (ix + iw / 2, 556)], SOFT, "d", 2.5, 8))
    parts.append(text(ix + iw / 2 + 14, 541, "starts", 20, MUTED))
    parts.append(panel(ix, 560, iw, 132))
    parts.append(mono(ix + iw / 2, 596, "gh", 26, INK, 700, "middle"))
    parts.append(text(ix + iw / 2, 626, "the pinned program", 20, MUTED, anchor="middle"))
    parts.append(key_chip(ix + 24, 642, iw - 48, 38, "stand-in", ACCENT2, size=19))
    parts.append(text(bx + 22, 732, "~/.ssh and .env stay unreadable", 20, MUTED))

    # Middle: the Keyling agent and its proxy pipeline.
    cx0, cw = 424, 432
    parts.append(zone(cx0, 140, cw, 632, "KEYLING AGENT · TRUSTED", ACCENT2, fop=0.06, sop=0.5))
    sx, sw = cx0 + 24, cw - 48
    mid = sx + sw / 2
    sh = 76
    ys = [200, 300, 400]
    parts.append(step(sx, ys[0], sw, sh, 1, "Local proxy", "gh.sock or 127.0.0.1:port", sub_mono=True))
    parts.append(step(sx, ys[1], sw, sh, 2, "Caller check", "pid · pinned cdhash · stand-in"))
    parts.append(step(sx, ys[2], sw, sh, 3, "Policy", "per-API allowlist and hard denies"))
    for a, b in ((ys[0], ys[1]), (ys[1], ys[2])):
        parts.append(arrow([(mid, a + sh), (mid, b - 2)], ACCENT2, "d", 2.5, 7))

    cy = 500
    chips = [(sx, 104, "allow", GREEN, "ok"), (sx + 116, 152, "Touch ID", AMBER, "touch"), (sx + 280, 104, "deny", ROSE, "no")]
    for x, w, label, color, kind in chips:
        parts.append(line([(x + w / 2, ys[2] + sh), (x + w / 2, cy - 2)], color, 2.5, opacity=0.8))
        parts.append(tinted(x, cy, w, 44, color, rx=22, fop=0.12, sop=0.6, sw=1.5))
        parts.append(badge(kind, x + 22, cy + 22, 13))
        parts.append(text(x + 42, cy + 29, label, 20, color, 700))
    parts.append(mono(sx + 332, cy + 70, "403", 19, ROSE, 600, "middle"))

    y4 = 588
    for x, w, _, color, _ in chips[:2]:
        parts.append(arrow([(x + w / 2, cy + 44), (x + w / 2, y4 - 2)], color, "d", 2.5, 7))
    parts.append(step(sx, y4, sw, sh, 4, "Unseal token", "Secure Enclave, unlock window"))
    y5 = 680
    parts.append(arrow([(mid, y4 + sh), (mid, y5 - 2)], ACCENT2, "d", 2.5, 7))
    parts.append(step(sx, y5, sw, sh, 5, "Send with the real token", "TLS, host from the sealed record"))

    parts.append(arrow([(ix + iw, 600), (410, 600), (410, 238), (sx - 2, 238)], SOFT, "r", 2.5, 8))

    # Right: the menu bar app beside the path, and upstream.
    rx0, rw = 888, 360
    parts.append(zone(rx0, 140, rw, 460, "KEYLING.APP · MENU BAR", MUTED))
    wx, ww = rx0 + 24, rw - 48
    parts.append(panel(wx, 200, ww, 228))
    parts.append(eye(wx + 34, 232, ACCENT2))
    parts.append(text(wx + 62, 240, "Watch", 23, INK, 700))
    parts.append(text(wx + 152, 240, "every 2 s", 19, MUTED))
    for i, s in enumerate(["fake password prompts", "keychain and cookie reads", "new apps, autostart", "hooks in dev tools"]):
        parts.append(f'<circle cx="{wx + 28}" cy="{276 + 32 * i}" r="3.5" fill="{MUTED}"/>')
        parts.append(text(wx + 44, 283 + 32 * i, s, 20, SOFT))
    parts.append(text(wx + 22, 410, "warns, never blocks", 20, AMBER, 700))

    parts.append(panel(wx, 446, ww, 130))
    parts.append(lock(wx + 32, 482, ACCENT2, 1.0))
    parts.append(text(wx + 62, 486, "Updater", 23, INK, 700))
    parts.append(text(wx + 22, 520, "installs only releases signed", 20, SOFT))
    parts.append(text(wx + 22, 548, "by the maintainer's key", 20, SOFT))

    parts.append(zone(rx0, 620, rw, 152, "UPSTREAM", MUTED))
    gw, gh_ = (ww - 12) / 2, 40
    for i, name in enumerate(["GitHub", "PostHog", "Discord", "your APIs"]):
        x = wx + (i % 2) * (gw + 12)
        y = 668 + (i // 2) * (gh_ + 10)
        parts.append(panel(x, y, gw, gh_))
        parts.append(text(x + gw / 2, y + 27, name, 20, INK, 600, "middle"))
    parts.append(arrow([(sx + sw, y5 + sh / 2), (wx - 4, y5 + sh / 2)], GREEN, "r", 3))

    parts.append(card_close(h))
    return "\n  ".join(parts)


# 3. The shell sandbox and the delete guard.

def sandbox():
    h = 860
    parts = [card_open(h, "Shell sandbox. Builds, tests, git and gh run as usual, and rebuildable folders can be deleted. Deletes in "
                          "your home folder and git discards ask you first with Touch ID. Reading SSH keys, cloud credentials and .env "
                          "files, writing agent settings, shell startup files or LaunchAgents, and running osascript, launchctl or sudo "
                          "are refused.",
                       [(640, 120, 520, 0.22)])]
    parts.append(heading("SHELL SANDBOX", "Every Bash call runs in keyling-shell under sandbox-exec"))

    cols = [
        ("ok", "Runs as usual", GREEN, [
            ("", ["builds, tests, commits", "git checkout, pull, rebase", "gh, behind the proxy"]),
            ("DELETES THAT PASS", ["node_modules, build,", "DerivedData, caches,", "temp files, git's own bookkeeping"]),
        ]),
        ("touch", "Asks you first", AMBER, [
            ("", ["rm in your home folder,", "/Applications or /Volumes", "git restore, reset --hard"]),
            ("AFTER TOUCH ID", ["exactly that command,", "those paths, once"]),
            ("NO ANSWER IN 110 S", ["nothing is deleted"]),
        ]),
        ("no", "Refused", ROSE, [
            ("READ", ["~/.ssh keys, ~/.aws, gh config", ".env in your code folders"]),
            ("WRITE", ["agent settings and hooks", "shell startup, LaunchAgents"]),
            ("RUN", ["osascript, open, launchctl", "crontab, sudo, tmux"]),
        ]),
    ]
    cw, gap, top, ch = 384, 28, 140, 456
    for i, (kind, title, color, groups) in enumerate(cols):
        x = 36 + i * (cw + gap)
        parts.append(tinted(x, top, cw, ch, color, rx=20, fop=0.05, sop=0.35, sw=1.5))
        parts.append(badge(kind, x + 42, top + 44, 20))
        parts.append(text(x + 76, top + 53, title, 26, color, 750))
        y = top + 108
        for label, items in groups:
            if label:
                parts.append(mono(x + 28, y, label, 18, color, 600, spacing=1.5))
                y += 34
            for s in items:
                parts.append(text(x + 28, y, s, 21, SOFT))
                y += 32
            y += 20

    fy = 664
    parts.append(eyebrow(56, fy - 26, "DELETE GUARD", AMBER))
    steps = [
        ("Agent runs rm", "rm -rf ~/old-app", True),
        ("Popup previews", "what goes, its size,|work only on this Mac", False),
        ("You decide", "Touch ID approves,|Don't Delete is default", False),
        ("One-time pass", "that command, those|paths, for 2 minutes", False),
    ]
    sgap = 40
    sw = (W - 72 - 3 * sgap) / 4
    for i, (title, sub, sub_mono) in enumerate(steps):
        x = 36 + i * (sw + sgap)
        decide = i == 2
        parts.append(tinted(x, fy, sw, 124, AMBER, fop=0.10, sop=0.6, sw=1.5) if decide else panel(x, fy, sw, 124))
        if decide:
            parts.append(fingerprint(x + 32, fy + 30, AMBER, 0.8))
        parts.append(text(x + (54 if decide else 22), fy + 40, title, 23, INK, 700))
        for j, sub_line in enumerate(sub.split("|")):
            parts.append((mono if sub_mono else text)(x + 22, fy + 76 + 28 * j, sub_line, 19, MUTED))
        if i < len(steps) - 1:
            parts.append(arrow([(x + sw + 8, fy + 62), (x + sw + sgap - 8, fy + 62)], AMBER, "r", 2.5, 7))
    parts.append(text(56, 826, "Not covered: Claude Code's own Read, Grep and Glob tools, and MCP servers from your user config.", 19, MUTED))

    parts.append(card_close(h))
    return "\n  ".join(parts)


(OUT / "how-simple.svg").write_text(simple() + "\n")
(OUT / "how-technical.svg").write_text(technical() + "\n")
(OUT / "how-sandbox.svg").write_text(sandbox() + "\n")
