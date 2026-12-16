"""Shared style for gen-diagrams.py: Keyling's dark theme tokens (Sources/Keyling/UI/Theme.swift),
cards, chips, glyphs and the line-field art, as SVG strings.

GitHub shows these through <img>, so each file is one self-contained dark card that reads the
same on its light and dark themes. Units are viewBox units of a 1200 wide card that GitHub shows
at about 800px: 19 here is about 13px on screen.
"""

import math
import re

# Theme.swift, dark palette, Electric blue accent.
BG_TOP, BG_BOTTOM = "#1d2026", "#07080a"
SURFACE = "#121418"
RAISED = "#1a1d22"
SEL = "#1d2128"
WELL = "#0e1013"
TEXT = "#eceef1"
MUTED = "#9299a5"
FAINT = "#5d636d"
ACCENT = "#3d8bff"
ACCENT2 = "#5fb0ff"
ACCENT_TEXT = "#6eaaff"
GREEN = "#4ade80"
ROSE = "#ff5c84"
# The app uses SwiftUI's .orange for "Needs Touch ID" and Watch notes: the dark system orange.
AMBER = "#ff9f0a"

FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Helvetica, Arial, sans-serif"
MONO = "ui-monospace, 'SF Mono', SFMono-Regular, Menlo, Consolas, monospace"
W = 1200


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def f(v):
    """Numbers as SVG wants them: short and deterministic."""
    r = round(v, 1)
    return str(int(r)) if r == int(r) else f"{r}"


# Text width, for the overflow check. Generous on purpose so a wider fallback font (Arial,
# Segoe UI) still fits where SF does.
_NARROW = set("ijlI.,:;'|!()[]{}/ ·")
_WIDE = set("mwMW@%")


def text_width(s, size, weight=400, mono=False):
    if mono:
        return len(s) * 0.61 * size
    w = 0.0
    for ch in s:
        if ch in _NARROW:
            w += 0.30
        elif ch in _WIDE:
            w += 0.86
        elif ch.isupper():
            w += 0.68
        elif ch.isdigit():
            w += 0.58
        else:
            w += 0.55
    return w * size * (1.07 if weight >= 600 else 1.0)


def wrap(s, size, maxw, weight=400, mono=False):
    s = re.sub(r"(\d) (s|h|min|ms|days?|characters|bytes?)\b", "\\1\u00a0\\2", s)
    out, cur = [], ""
    for word in s.split(" "):
        trial = f"{cur} {word}" if cur else word
        if cur and text_width(trial, size, weight, mono) > maxw:
            out.append(cur)
            cur = word
        else:
            cur = trial
    return out + [cur]


class Canvas:
    """One diagram: a rounded dark card with an accent glow, collecting parts in order."""

    def __init__(self, name, h, label, glows=()):
        self.name, self.h, self.label = name, h, label
        self.parts = []
        self.defs = []
        self.overflows = []
        self.glows = list(glows)

    def add(self, *parts):
        self.parts.extend(p for p in parts if p)

    def fit(self, s, x, size, weight, mono, anchor, maxw):
        if maxw is None:
            return
        need = text_width(s, size, weight, mono)
        if need > maxw:
            self.overflows.append(f"{self.name}: '{s}' needs {need:.0f} > {maxw:.0f}")

    def text(self, x, y, s, size=19, fill=TEXT, weight=400, anchor="start", mono=False, spacing=None, maxw=None, opacity=None):
        if size < 15:
            self.overflows.append(f"{self.name}: '{s}' at {size} is too small to read at 800px wide")
        self.fit(s, x, size, weight, mono, anchor, maxw)
        ls = f' letter-spacing="{spacing}"' if spacing is not None else ""
        op = f' fill-opacity="{opacity}"' if opacity is not None else ""
        fam = "M" if mono else "S"
        an = "" if anchor == "start" else f' text-anchor="{anchor}"'
        self.add(f'<text x="{f(x)}" y="{f(y)}" class="{fam}" font-size="{size}" font-weight="{weight}" fill="{fill}"'
                 f'{an}{ls}{op}>{esc(s)}</text>')

    def mono(self, x, y, s, size=17, fill=TEXT, weight=500, anchor="start", maxw=None):
        self.text(x, y, s, size, fill, weight, anchor, True, None, maxw)

    def lines(self, x, y, rows, size=18, fill=MUTED, lh=26, weight=400, mono=False, maxw=None):
        for i, s in enumerate(rows):
            self.text(x, y + i * lh, s, size, fill, weight, mono=mono, maxw=maxw)
        return y + len(rows) * lh

    def para(self, x, y, s, size=16, maxw=300, fill=MUTED, lh=None, weight=400, mono=False):
        """Wrapped text; returns the baseline after the last line."""
        lh = lh or round(size * 1.42)
        rows = wrap(s, size, maxw, weight, mono)
        return self.lines(x, y, rows, size, fill, lh, weight, mono, maxw)

    def bullet(self, x, y, s, size=16, maxw=300, color=MUTED, dot_color=FAINT, fill=None, lh=None):
        self.add(dot(x + 3, y - size * 0.34, dot_color, 3.2))
        return self.para(x + 16, y, s, size, maxw - 16, fill or color, lh)

    def eyebrow(self, x, y, s, color=MUTED, bar=ACCENT, maxw=None):
        """The app's section label: a short accent bar, then small mono caps with wide spacing."""
        if bar:
            self.add(f'<rect x="{f(x)}" y="{f(y - 12)}" width="3" height="14" rx="1.5" fill="{bar}"/>')
            x += 11
        need = len(s) * (0.61 * 14 + 2.2)
        if maxw is not None and need > maxw:
            self.overflows.append(f"{self.name}: eyebrow '{s}' needs {need:.0f} > {maxw:.0f}")
        self.add(f'<text x="{f(x)}" y="{f(y)}" class="M" font-size="14" font-weight="600" fill="{color}" letter-spacing="2.2">{esc(s)}</text>')

    def header(self, kicker, title, sub=None):
        self.text(48, 62, kicker, 15, ACCENT_TEXT, 600, mono=True, spacing=2.6)
        self.text(48, 102, title, 31, TEXT, 700, spacing=-0.4, maxw=W - 96)
        if sub:
            self.text(48, 134, sub, 19, MUTED, maxw=W - 96)

    def svg(self):
        if self.overflows:
            raise SystemExit("text overflows:\n  " + "\n  ".join(self.overflows))
        h = self.h
        glow_defs = "".join(
            f'<radialGradient id="g{i}" gradientUnits="userSpaceOnUse" cx="{f(x)}" cy="{f(y)}" r="{f(r)}">'
            f'<stop offset="0" stop-color="{c}" stop-opacity="{a}"/>'
            f'<stop offset="0.55" stop-color="{c}" stop-opacity="{a * 0.25:.3f}"/>'
            f'<stop offset="1" stop-color="{c}" stop-opacity="0"/></radialGradient>'
            for i, (x, y, r, a, c) in enumerate((g + (ACCENT,))[:5] for g in self.glows))
        glow_rects = "".join(f'<rect width="{W}" height="{h}" fill="url(#g{i})"/>' for i in range(len(self.glows)))
        head = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{h}" viewBox="0 0 {W} {h}" role="img" '
                f'aria-label="{esc(self.label)}">\n'
                f'<style>.S{{font-family:{FONT}}}.M{{font-family:{MONO}}}</style>\n'
                f'<defs><linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{BG_TOP}"/>'
                f'<stop offset="1" stop-color="{BG_BOTTOM}"/></linearGradient>'
                f'<linearGradient id="hole" gradientUnits="userSpaceOnUse" x1="-62" y1="-100" x2="-18.6" y2="142">'
                f'<stop offset="0" stop-color="#c5dcff"/><stop offset="0.45" stop-color="{ACCENT}"/>'
                f'<stop offset="1" stop-color="{ACCENT2}"/></linearGradient>'
                f'<linearGradient id="btn" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{ACCENT}"/>'
                f'<stop offset="1" stop-color="#2f6fe0"/></linearGradient>'
                f'{glow_defs}{"".join(self.defs)}'
                f'<clipPath id="card"><rect width="{W}" height="{h}" rx="24"/></clipPath></defs>\n'
                f'<g clip-path="url(#card)"><rect width="{W}" height="{h}" fill="url(#bg)"/>{glow_rects}\n')
        tail = (f'\n</g><rect x="0.75" y="0.75" width="{W - 1.5}" height="{h - 1.5}" rx="23.5" fill="none" '
                f'stroke="#ffffff" stroke-opacity="0.08" stroke-width="1.5"/>\n</svg>\n')
        return head + "\n".join(self.parts) + tail


# Shapes.

def rect(x, y, w, h, rx=16, fill=SURFACE, fop=None, stroke="#ffffff", sop=0.07, sw=1, dash=None):
    fo = f' fill-opacity="{fop}"' if fop is not None else ""
    st = f' stroke="{stroke}" stroke-opacity="{sop}" stroke-width="{sw}"' if stroke else ""
    da = f' stroke-dasharray="{dash}"' if dash else ""
    return f'<rect x="{f(x)}" y="{f(y)}" width="{f(w)}" height="{f(h)}" rx="{f(rx)}" fill="{fill}"{fo}{st}{da}/>'


def card(x, y, w, h, rx=16):
    """A raised surface card with a hairline, like the app's grouped sections."""
    return rect(x, y, w, h, rx, SURFACE, 0.94, "#ffffff", 0.08)


def row_card(x, y, w, h, rx=12):
    return rect(x, y, w, h, rx, RAISED, 0.9, "#ffffff", 0.06)


def tinted(x, y, w, h, color, rx=16, fop=0.15):
    """State as a quiet tinted fill behind a neutral hairline, never a coloured ring."""
    return rect(x, y, w, h, rx, SURFACE, 0.94, "#ffffff", 0.08) + rect(x, y, w, h, rx, color, fop, None)


def hairline(x0, x1, y):
    return f'<path d="M{f(x0)} {f(y)}H{f(x1)}" stroke="#ffffff" stroke-opacity="0.07" stroke-width="1"/>'


def dot(x, y, color, r=4.5):
    return f'<circle cx="{f(x)}" cy="{f(y)}" r="{r}" fill="{color}"/>'


def chip(cv, x, y, label, color=None, size=16, mono=False, h=30, dot_color=None, pad=13, glyph_name=None, fill=None):
    """A capsule: tinted by `color`, or a neutral selection fill. Returns its width."""
    tw = text_width(label, size, 600, mono)
    lead = 0
    if dot_color:
        lead = 14
    if glyph_name:
        lead = 22
    w = pad * 2 + lead + tw
    if color:
        cv.add(rect(x, y, w, h, h / 2, color, 0.15, None))
    else:
        cv.add(rect(x, y, w, h, h / 2, fill or SEL, None, "#ffffff", 0.06))
    if dot_color:
        cv.add(dot(x + pad + 3.5, y + h / 2, dot_color, 4))
    if glyph_name:
        cv.add(glyph(glyph_name, x + pad - 2, y + h / 2 - 9, 18, color or TEXT))
    # Centred in the room the estimate leaves, so a narrower real font keeps even padding.
    cv.text(x + pad + lead + tw / 2, y + h / 2 + size * 0.36, label, size, color or TEXT, 600, "middle", mono)
    return w


def button(cv, x, y, label, size=16, h=32):
    tw = text_width(label, size, 600)
    w = tw + 30
    cv.add(f'<rect x="{f(x)}" y="{f(y)}" width="{f(w)}" height="{h}" rx="{h / 2}" fill="url(#btn)"/>')
    cv.text(x + w / 2, y + h / 2 + size * 0.36, label, size, "#04101f", 650, "middle")
    return w


# Arrows: a line through points, the last one is the tip.

def arrow(points, color, width=2.2, head=8, dash=None, opacity=1):
    (x1, y1), (x2, y2) = points[-2], points[-1]
    d = math.hypot(x2 - x1, y2 - y1) or 1
    ux, uy = (x2 - x1) / d, (y2 - y1) / d
    stem = points[:-1] + [(x2 - ux * head * 1.1, y2 - uy * head * 1.1)]
    da = f' stroke-dasharray="{dash}"' if dash else ""
    path = "M" + "L".join(f"{f(x)} {f(y)}" for x, y in stem)
    bx, by = x2 - ux * head * 1.5, y2 - uy * head * 1.5
    px, py = -uy * head * 0.72, ux * head * 0.72
    return (f'<path d="{path}" fill="none" stroke="{color}" stroke-width="{width}" stroke-opacity="{opacity}" '
            f'stroke-linecap="round" stroke-linejoin="round"{da}/>'
            f'<path d="M{f(x2)} {f(y2)}L{f(bx + px)} {f(by + py)}L{f(bx - px)} {f(by - py)}Z" fill="{color}" fill-opacity="{opacity}"/>')


def line(points, color, width=2, dash=None, opacity=1):
    da = f' stroke-dasharray="{dash}"' if dash else ""
    path = "M" + "L".join(f"{f(x)} {f(y)}" for x, y in points)
    return (f'<path d="{path}" fill="none" stroke="{color}" stroke-width="{width}" stroke-opacity="{opacity}" '
            f'stroke-linecap="round" stroke-linejoin="round"{da}/>')


# Glyphs on a 24-unit grid, stroked like SF Symbols.

_GLYPHS = {
    "check": '<path d="M6.5 12.5l3.6 3.6 7.6-8.2"/>',
    "x": '<path d="M7.5 7.5l9 9M16.5 7.5l-9 9"/>',
    "touch": '<path d="M9 19.5V11a3 3 0 0 1 6 0v6.5"/><path d="M6 20V11a6 6 0 0 1 12 0v4.5"/>'
             '<path d="M3 16.5V11a9 9 0 0 1 18 0v1.5"/><path d="M12 11v9"/>',
    "lock": '<rect x="5.5" y="10.5" width="13" height="9.5" rx="2.2"/><path d="M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5"/>',
    "key": '<circle cx="8" cy="12" r="3.6"/><path d="M11.6 12H20.5M17.5 12v3.2M20.5 12v2.4"/>',
    "shield": '<path d="M12 3 19 5.8v5.7c0 4.4-3 7.7-7 9.5-4-1.8-7-5.1-7-9.5V5.8Z"/>',
    "shieldcheck": '<path d="M12 3 19 5.8v5.7c0 4.4-3 7.7-7 9.5-4-1.8-7-5.1-7-9.5V5.8Z"/><path d="M9 12.2l2.2 2.2 4-4.2"/>',
    "shieldx": '<path d="M12 3 19 5.8v5.7c0 4.4-3 7.7-7 9.5-4-1.8-7-5.1-7-9.5V5.8Z"/><path d="M12 8v5M12 16.2v.1"/>',
    "eye": '<path d="M2.5 12S6 5.8 12 5.8 21.5 12 21.5 12 18 18.2 12 18.2 2.5 12 2.5 12Z"/><circle cx="12" cy="12" r="3"/>',
    "terminal": '<rect x="3" y="4.5" width="18" height="15" rx="3"/><path d="M7 9.5l3 2.5-3 2.5M12.5 15H17"/>',
    "person": '<circle cx="12" cy="8.5" r="3.6"/><path d="M5 19.5c1-3.6 3.8-5.5 7-5.5s6 1.9 7 5.5"/>',
    "globe": '<circle cx="12" cy="12" r="8.5"/><path d="M3.5 12h17M12 3.5c2.8 2.4 2.8 14.6 0 17M12 3.5c-2.8 2.4-2.8 14.6 0 17"/>',
    "phone": '<rect x="6.5" y="2.8" width="11" height="18.4" rx="2.6"/><path d="M10.8 18h2.4"/>',
    "android": '<path d="M4.5 17.5a7.5 7.5 0 0 1 15 0Z"/><path d="M8 10.5 6.3 7.8M16 10.5l1.7-2.7"/>'
               '<circle cx="9.3" cy="14.3" r=".6"/><circle cx="14.7" cy="14.3" r=".6"/>',
    "server": '<rect x="4" y="4.5" width="16" height="6.5" rx="1.8"/><rect x="4" y="13" width="16" height="6.5" rx="1.8"/>'
              '<path d="M7.5 7.8h.1M7.5 16.2h.1"/>',
    "folder": '<path d="M3.5 7.5a2 2 0 0 1 2-2h4l2 2h7a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2Z"/>',
    "bell": '<path d="M6 16v-5a6 6 0 0 1 12 0v5l1.5 2h-15Z"/><path d="M10 20.5h4"/>',
    "sparkle": '<path d="M12 3.5l1.8 5.2 5.2 1.8-5.2 1.8L12 17.5l-1.8-5.2L5 10.5l5.2-1.8Z"/>',
    "trash": '<path d="M4.5 7h15M9.5 7V4.8h5V7M6.8 7l1 12.6h8.4l1-12.6"/>',
    "log": '<rect x="5" y="3.5" width="14" height="17" rx="2.4"/><path d="M8.5 8.5h7M8.5 12h7M8.5 15.5h4.5"/>',
    "warn": '<path d="M12 4 21 19.5H3Z"/><path d="M12 10v4.2M12 16.8v.1"/>',
    "clock": '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
    "window": '<rect x="3" y="4.5" width="18" height="15" rx="2.6"/><path d="M3 9h18"/>',
    "download": '<path d="M12 4v10.5M7.8 10.5 12 14.7l4.2-4.2M5 19.5h14"/>',
    "search": '<circle cx="10.5" cy="10.5" r="6"/><path d="M15 15l5 5"/>',
    "power": '<path d="M12 3.5v8"/><path d="M7.2 6.5a7.5 7.5 0 1 0 9.6 0"/>',
    "hook": '<path d="M9 3.5v10a4.5 4.5 0 0 0 9 0v-2"/><path d="M15.5 13l2.5-2.5 2.5 2.5"/>',
    "toggle": '<rect x="2.5" y="7" width="19" height="10" rx="5"/><circle cx="16.5" cy="12" r="3"/>',
    "box": '<path d="M12 3 20 7.5v9L12 21l-8-4.5v-9Z"/><path d="M4 7.5 12 12l8-4.5M12 12v9"/>',
    "menubar": '<rect x="2.5" y="5" width="19" height="14" rx="2.5"/><path d="M2.5 9.5h19"/><circle cx="17.5" cy="7.3" r=".7"/>',
    "cpu": '<rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9.5 3v3M14.5 3v3M9.5 18v3M14.5 18v3M3 9.5h3M3 14.5h3M18 9.5h3M18 14.5h3"/>',
}


def glyph(name, x, y, size, color, width=1.9):
    s = size / 24
    return (f'<g transform="translate({f(x)} {f(y)}) scale({s:.3f})" fill="none" stroke="{color}" '
            f'stroke-width="{width}" stroke-linecap="round" stroke-linejoin="round">{_GLYPHS[name]}</g>')


def tile(x, y, size, color, name, rx=None, fop=0.15):
    """An icon on a tinted square, like Home's Watch tile or a secret's brand tile."""
    rx = size * 0.28 if rx is None else rx
    g = size * 0.6
    return rect(x, y, size, size, rx, color, fop, None) + glyph(name, x + (size - g) / 2, y + (size - g) / 2, g, color, 2.0)


def neutral_tile(x, y, size, name, color=TEXT):
    g = size * 0.6
    return rect(x, y, size, size, size * 0.28, SEL, None, "#ffffff", 0.07) + glyph(name, x + (size - g) / 2, y + (size - g) / 2, g, color, 1.9)


def badge(x, y, kind, r=15):
    """The three outcomes as round tinted marks: ok, touch, no."""
    color, name = {"ok": (GREEN, "check"), "touch": (AMBER, "touch"), "no": (ROSE, "x")}[kind]
    g = r * 1.45
    return (f'<circle cx="{f(x)}" cy="{f(y)}" r="{r}" fill="{SURFACE}"/>'
            f'<circle cx="{f(x)}" cy="{f(y)}" r="{r}" fill="{color}" fill-opacity="0.18"/>'
            + glyph(name, x - g / 2, y - g / 2, g, color, 2.4))


# The line field: short dashes along the contours of a shape (FieldArt.swift).

KEYHOLE_PATH = "M21 32.6 32 142H-32L-21 32.6A62 62 0 1 1 21 32.6Z"


def keyhole_distance(x, y):
    c = math.hypot(x, y + 38) - 62
    w = 18 + (y + 10) * 0.1
    qx, qy = abs(x) - w, abs(y - 60) - 70
    b = math.hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0)
    return min(c, b)


def _polygon_distance(points):
    def d(x, y):
        best, inside = float("inf"), False
        j = len(points) - 1
        for i in range(len(points)):
            ax, ay = points[j]
            bx, by = points[i]
            ex, ey, wx, wy = bx - ax, by - ay, x - ax, y - ay
            t = max(0.0, min(1.0, (wx * ex + wy * ey) / max(ex * ex + ey * ey, 1e-9)))
            best = min(best, math.hypot(wx - ex * t, wy - ey * t))
            if (ay > y) != (by > y) and x < ax + (y - ay) / (by - ay) * ex:
                inside = not inside
            j = i
        return -best if inside else best
    return d


def _shield_points():
    top, bottom, width, shoulder = -150.0, 170.0, 138.0, -122.0
    pts = [(-width + i / 24 * 2 * width, 0.0) for i in range(25)]
    pts = [(x, top + (shoulder - top) * (x / width) ** 2) for x, _ in pts]
    side = []
    for i in range(1, 33):
        u = i / 32
        side.append((width * (1 - u ** 2.4) ** 0.62, shoulder + (bottom - shoulder) * u))
    pts += side
    pts += [(-x, y) for x, y in reversed(side[:-1])]
    return pts


SHIELD_POINTS = _shield_points()
shield_distance = _polygon_distance(SHIELD_POINTS)
SHIELD_PATH = "M" + "L".join(f"{f(x)} {f(y)}" for x, y in SHIELD_POINTS) + "Z"


def person_distance(x, y):
    h = math.hypot(x, y + 78) - 62
    e = (math.hypot(x / 128, (y - 150) / 112) - 1) * 112
    return min(h, max(e, y - 150))


PERSON_PATH = ("M-62 -78A62 62 0 1 0 62 -78A62 62 0 1 0 -62 -78Z"
               "M-128 150A128 112 0 0 1 128 150Z")


def field(distance, cx, cy, scale, box, fade, color=ACCENT, step=30, width=2.2, opacity=1.0, length=8.0, skip_inside=6):
    """Dashes on a grid (art units), each lying along the shape's contour, fading with distance."""
    x0, y0, x1, y1 = box
    e = 0.01
    buckets = {}
    i = math.floor((x0 - cx) / scale / step)
    while i * step <= (x1 - cx) / scale:
        j = math.floor((y0 - cy) / scale / step)
        while j * step <= (y1 - cy) / scale:
            x, y = i * step, j * step + 10
            j += 1
            d = distance(x, y)
            if d < skip_inside:
                continue
            nx = distance(x + e, y) - distance(x - e, y)
            ny = distance(x, y + e) - distance(x, y - e)
            m = math.hypot(nx, ny) or 1
            tx, ty = -ny / m, nx / m
            near = math.exp(-d / 80)
            ln = length * (0.5 + 0.6 * near)
            op = (0.12 + 0.88 * near) * max(0.0, 1 - math.hypot(x, y) / fade) ** 1.25
            if op < 0.03:
                continue
            px, py = cx + x * scale, cy + y * scale
            if not (x0 <= px <= x1 and y0 <= py <= y1):
                continue
            k = round(op * 10) / 10
            buckets.setdefault(k, []).append((px - tx * ln * scale, py - ty * ln * scale, px + tx * ln * scale, py + ty * ln * scale))
        i += 1
    paths = []
    for k in sorted(buckets):
        d = "".join(f"M{a:.0f} {b:.0f}L{c:.0f} {dd:.0f}" for a, b, c, dd in buckets[k])
        paths.append(f'<path d="{d}" stroke-opacity="{k:.1f}"/>')
    return (f'<g stroke="{color}" stroke-width="{width}" stroke-linecap="round" fill="none" opacity="{opacity}">'
            + "".join(paths) + "</g>")


def keyhole(cx, cy, s):
    return f'<path d="{KEYHOLE_PATH}" transform="translate({f(cx)} {f(cy)}) scale({s})" fill="url(#hole)"/>'


def outline(path, cx, cy, s, color, opacity=0.7):
    """The dashed edge the app draws on top of a field."""
    return (f'<path d="{path}" transform="translate({f(cx)} {f(cy)}) scale({s})" fill="none" stroke="{color}" '
            f'stroke-opacity="{opacity}" stroke-width="{f(1.6 / s)}" stroke-dasharray="{f(3 / s)} {f(7 / s)}" stroke-linecap="round"/>')
