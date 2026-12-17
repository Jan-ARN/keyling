#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The living field's lens, shockwave, bloom and colour shift in one pass over the drawn field
// (mesh and lines). LivingField.swift sets every argument; its SwiftUI drawing is the fallback.
//
// The lens outline comes as line segments (ax, ay, bx, by) in the shape's own units, centred on
// `shapeCenter`; `unit` is points per shape unit.

static float lensDistance(float2 p, device const float *segments, int count) {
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

[[ stitchable ]] half4 livingField(float2 position, SwiftUI::Layer layer,
                                   float2 lens, float lensHeight, float2 shapeCenter, float unit, float4 lensBox,
                                   device const float *segments, int count,
                                   float lensOpen, float glow, float rim, float veil, float vignette, float2 size,
                                   half4 base, half4 hue, half4 rimColor,
                                   float ringRadius, float ringStrength, float bloom, float coreBloom, half4 shot) {
    float2 toLens = position - lens;
    float d = length(toLens);
    float2 dir = toLens / max(d, 1.0);

    // Shockwave: one calm ripple, the field bending outward a few points as the ring passes.
    float front = (d - ringRadius) / 24.0;
    float wave = ringStrength * 6.0 * exp(-front * front);
    half4 color = layer.sample(position - dir * wave);

    // Colour shift: the shot's tone washes over the field behind the front and fades with it.
    float behind = ringRadius > 0 ? smoothstep(ringRadius + 40.0, ringRadius - 120.0, d) : 0.0;
    color.rgb = mix(color.rgb, shot.rgb * color.a, half(0.18 * ringStrength * behind + 0.25 * bloom * exp(-d / (lensHeight * 2.0))));

    // The lens: the field behind it magnified, darkened while locked and lit while open.
    if (all(position > lensBox.xy) && all(position < lensBox.zw)) {
        float sd = lensDistance(toLens / unit + shapeCenter, segments, count) * unit;
        float inside = 1.0 - smoothstep(-0.5, 0.5, sd);
        if (inside > 0) {
            half4 lensed = layer.sample(lens + toLens / 1.8);
            lensed = mix(lensed, base, half(0.62 * (1.0 - 0.55 * lensOpen)));
            float light = 0.8 * glow * mix(1.0, 0.35, clamp(d / (lensHeight * 0.7), 0.0, 1.0));
            lensed.rgb = mix(lensed.rgb, hue.rgb, half(light));
            color = mix(color, lensed, half(inside));
        }
        float halo = exp(-sd * sd / 9.0) * 0.3 + exp(-sd * sd / 0.5) * 1.2;
        color.rgb = mix(color.rgb, rimColor.rgb, half(min(1.0, rim * halo)));
    }

    // Bloom out of the lens, with a white core on dark.
    color.rgb = mix(color.rgb, shot.rgb, half(0.75 * bloom * max(0.0, 1.0 - d / (lensHeight * 2.6))));
    color.rgb = mix(color.rgb, half3(1.0), half(0.45 * coreBloom * max(0.0, 1.0 - d / (lensHeight * 0.6))));

    // The ring itself: a wide glow, a band and a thin line.
    float x = d - ringRadius;
    float ring = ringRadius > 0 ? ringStrength * (0.12 * exp(-x * x / 121.0) + 0.25 * exp(-x * x / 20.0) + 0.6 * exp(-x * x / 1.0)) : 0.0;
    color.rgb = mix(color.rgb, shot.rgb, half(min(1.0, ring)));

    // Away from the lens a veil calms the field for text; on dark, the corners sink.
    float calm = veil * 0.6 * smoothstep(lensHeight * 0.7, lensHeight * 3.0, d);
    float2 fromCenter = position - size * 0.5;
    float corners = vignette * 0.45 * smoothstep(min(size.x, size.y) * 0.3, max(size.x, size.y) * 0.8, length(fromCenter));
    color.rgb = mix(color.rgb, base.rgb, half(max(calm, corners)));
    return color;
}
