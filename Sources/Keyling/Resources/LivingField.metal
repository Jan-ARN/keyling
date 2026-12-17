#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The living field, ported line for line from the Living Field mockup's WebGL fragment shader:
// domain-warped simplex noise in four octaves, five drifting metaballs, the keyhole lens, the
// bloom and the ripple, then the mockup's tone map, vignette and dither. LivingField.swift steps
// the clock and the levels; this only draws one frame of them.
//
// GL counts y upward and in buffer pixels; SwiftUI counts y downward in points. `p0` below is the
// mockup's fc/H, so every constant keeps its meaning.

static float3 mod289(float3 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
static float2 mod289(float2 x) { return x - floor(x * (1.0 / 289.0)) * 289.0; }
static float3 permute(float3 x) { return mod289(((x * 34.0) + 1.0) * x); }

static float snoise(float2 v) {
    const float4 C = float4(0.211324865405187, 0.366025403784439, -0.577350269189626, 0.024390243902439);
    float2 i = floor(v + dot(v, C.yy));
    float2 x0 = v - i + dot(i, C.xx);
    float2 i1 = (x0.x > x0.y) ? float2(1.0, 0.0) : float2(0.0, 1.0);
    float4 x12 = x0.xyxy + C.xxzz;
    x12.xy -= i1;
    i = mod289(i);
    float3 p = permute(permute(i.y + float3(0.0, i1.y, 1.0)) + i.x + float3(0.0, i1.x, 1.0));
    float3 m = max(0.5 - float3(dot(x0, x0), dot(x12.xy, x12.xy), dot(x12.zw, x12.zw)), 0.0);
    m = m * m;
    m = m * m;
    float3 x = 2.0 * fract(p * C.www) - 1.0;
    float3 h = abs(x) - 0.5;
    float3 ox = floor(x + 0.5);
    float3 a0 = x - ox;
    m *= 1.79284291400159 - 0.85373472095314 * (a0 * a0 + h * h);
    float3 g;
    g.x = a0.x * x0.x + h.x * x0.y;
    g.yz = a0.yz * x12.xz + h.yz * x12.yw;
    return 130.0 * dot(m, g);
}

static float fbm(float2 p) {
    float f = 0.0, a = 0.5;
    for (int i = 0; i < 4; i++) {
        f += a * snoise(p);
        p = p * 2.02 + float2(1.7, 9.2);
        a *= 0.5;
    }
    return f;
}

static float sdTrap(float2 p, float r1, float r2, float he) {
    float2 k1 = float2(r2, he);
    float2 k2 = float2(r2 - r1, 2.0 * he);
    p.x = abs(p.x);
    float2 ca = float2(p.x - min(p.x, (p.y < 0.0) ? r1 : r2), abs(p.y) - he);
    float2 cb = p - k1 + k2 * clamp(dot(k1 - p, k2) / dot(k2, k2), 0.0, 1.0);
    float s = (cb.x < 0.0 && ca.y < 0.0) ? -1.0 : 1.0;
    return s * sqrt(min(dot(ca, ca), dot(cb, cb)));
}

static float keyhole(float2 q) {
    float c = length(q - float2(0.0, 0.28)) - 0.34;
    float t = sdTrap(q - float2(0.0, -0.22), 0.30, 0.13, 0.40);
    float k = 0.08;
    float h = clamp(0.5 + 0.5 * (t - c) / k, 0.0, 1.0);
    return mix(t, c, h) - k * h * (1.0 - h);
}

// Any other FieldShape (shield, person): its outline as segments (ax, ay, bx, by) in shape units,
// y down, centred on `shapeCenter`. Signed distance in the same units.
static float segmentDistance(float2 p, device const float *segments, int count) {
    float best = 1e9;
    bool inside = false;
    for (int i = 0; i + 3 < count; i += 4) {
        float2 a = float2(segments[i], segments[i + 1]), b = float2(segments[i + 2], segments[i + 3]);
        float2 e = b - a, w = p - a;
        float f = clamp(dot(w, e) / max(dot(e, e), 1e-6), 0.0, 1.0);
        best = min(best, length(w - e * f));
        if ((a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) / (b.y - a.y) * e.x) inside = !inside;
    }
    return inside ? -best : best;
}

[[ stitchable ]] half4 livingField(float2 position, half4 unused,
                                   float2 size, float uT,
                                   float uEnergy, float uOpen, float uAlert, float uGather, float uOk, float uFail,
                                   float uLensOpen, float uBloom,
                                   float3 uLens, float4 uRip, half4 uRipCol,
                                   float useSegments, float2 shapeCenter, float shapeUnit,
                                   device const float *segments, int count,
                                   half4 rest, float restMix, float veil, float dark) {
    float H = size.y;
    float2 fc = float2(position.x, H - position.y);
    float2 p0 = fc / H;
    float2 p = p0;
    float2 L = float2(uLens.x, H - uLens.y) / H;
    float S = uLens.z / H;
    float2 d = p - L;
    float r = length(d) + 1e-4;
    float2 n = d / r;
    float t = uT;
    float ring = 0.0;
    if (uRip.z >= 0.0) {
        float2 rc = float2(uRip.x, H - uRip.y) / H;
        float2 rd = p - rc;
        float rr = length(rd) + 1e-4;
        float R = uRip.z * 0.75;
        ring = exp(-pow((rr - R) * 16.0, 2.0)) * exp(-uRip.z * 1.1) * uRip.w;
        p += rd / rr * ring * 0.035;
    }
    float g = uGather * exp(-r * 1.6);
    float ang = g * 1.4;
    float2x2 rot = float2x2(float2(cos(ang), -sin(ang)), float2(sin(ang), cos(ang)));
    p = L + rot * (p - L) * (1.0 - g * 0.35);
    float k;
    if (useSegments > 0.5) {
        // Shape units are y down; p0 - L is y up.
        float2 q = (p0 - L) / S;
        k = segmentDistance(float2(q.x, -q.y) * shapeUnit + shapeCenter, segments, count) / shapeUnit;
    } else {
        k = keyhole((p0 - L) / S);
    }
    float inside = smoothstep(0.02, -0.02, k);
    float2 pl = mix(p, L + (p - L) * 0.5 + float2(0.0, 0.02), inside);
    pl += n * exp(-abs(k) * 25.0) * 0.012;
    float n1 = fbm(pl * 1.5 + float2(t * 0.05, -t * 0.035));
    float n2 = fbm(pl * 2.4 + n1 * 1.6 + float2(-t * 0.03, t * 0.05));
    float band = smoothstep(-0.1, 0.75, n2 + 0.25 * sin(pl.x * 2.0 + t * 0.2));
    float3 accent = float3(0.24, 0.55, 1.0), sky = float3(0.37, 0.69, 1.0), violet = float3(0.55, 0.45, 1.0);
    float3 rose = float3(1.0, 0.36, 0.52), green = float3(0.29, 0.87, 0.5);
    float3 hue = mix(accent, mix(sky, violet, smoothstep(-0.3, 0.5, n1)), 0.55);
    // Keyling's addition: a page may rest in another colour (Watch rests in green).
    hue = mix(hue, float3(rest.rgb), restMix);
    hue = mix(hue, rose, clamp(uAlert * 0.85 + uFail * 0.7, 0.0, 1.0));
    hue = mix(hue, green, uOk * 0.8);
    float3 col = float3(0.039, 0.043, 0.051) + float3(0.02, 0.035, 0.07) * (1.0 + n1);
    float level = 0.10 + 0.30 * uOpen + 0.35 * uEnergy + 0.15 * uAlert;
    col += hue * band * level * (0.55 + 0.45 * exp(-r * 1.2));
    float mb = 0.0;
    for (int i = 0; i < 5; i++) {
        float fi = float(i);
        float2 c = L + (1.0 - uGather * 0.75) * float2(cos(t * (0.11 + fi * 0.03) + fi * 1.7), sin(t * (0.13 + fi * 0.025) + fi * 2.3)) * float2(0.55, 0.32);
        float2 dd = pl - c;
        mb += (0.010 + 0.004 * fi) / dot(dd, dd);
    }
    col += hue * smoothstep(0.8, 2.4, mb) * (0.05 + 0.18 * uEnergy + 0.10 * uOpen);
    col = mix(col, col * 0.35 + hue * (0.12 + 0.6 * uLensOpen) * (0.6 + 0.4 * band), inside);
    float rim = exp(-abs(k) * 28.0) * (0.10 + 0.35 * uLensOpen + 0.3 * uAlert);
    col += mix(float3(0.85, 0.9, 1.0), hue, 0.5) * rim;
    col += hue * uBloom * exp(-r * 2.5) * 1.2 + float3(1.0) * uBloom * exp(-r * 9.0) * 0.6;
    col += float3(uRipCol.rgb) * ring * 0.9;
    float2 uv = fc / size;
    col *= 0.75 + 0.25 * smoothstep(1.1, 0.2, length(uv - 0.5) * 1.4);
    col = 1.0 - exp(-col * 1.35);
    col += (fract(sin(dot(fc * 2.0, float2(12.9898, 78.233))) * 43758.5453) - 0.5) / 255.0;
    // Keyling's additions. A veil calms a small field away from its lens, for text on it.
    float3 base = float3(0.039, 0.043, 0.051);
    col = mix(col, base, veil * 0.6 * smoothstep(0.7, 3.0, r / max(S * 1.24, 1e-4)));
    // The mockup is dark only. In light mode the same light becomes ink on the light background.
    if (dark < 0.5) {
        // Brightness flips to ink; the hue keeps its sign, so a rose ripple stays rose.
        float3 d = col - base;
        float l = dot(d, float3(0.299, 0.587, 0.114));
        col = float3(0.965, 0.969, 0.973) - l * 0.55 + (d - l) * 0.8;
    }
    return half4(half3(col), 1.0);
}
