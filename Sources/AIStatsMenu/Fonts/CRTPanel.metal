// Rebuild from the repository root:
// xcrun -sdk macosx metal -std=metal3.1 -c Sources/AIStatsMenu/Fonts/CRTPanel.metal -o /tmp/CRTPanel.air
// xcrun -sdk macosx metallib /tmp/CRTPanel.air -o Sources/AIStatsMenu/Fonts/CRTPanel.metallib
// unlink /tmp/CRTPanel.air
#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float noise(float2 p) {
    float3 v = fract(p.xyx * float3(.1031, .1030, .0973));
    v += dot(v, v.yzx + 33.33);
    return fract((v.x + v.y) * v.z);
}

[[ stitchable ]] half4 crtPanel(float2 position, SwiftUI::Layer layer, float2 size,
                               float curvature, float scanline, float grille, float aberration,
                               float vignette, float bloom, float glitch, float time) {
    float2 uv = position / size;
    float2 c = uv * 2 - 1;
    float2 warp = c * c.yx * c.yx * curvature * size * .5;
    float2 raster = position + warp;
    float2 edge = min(raster, size - raster);
    float bezel = smoothstep(0.f, 1.f, 12.f - length(max(12.f - edge, 0.f)));
    float3 interference = 0;
    if (glitch > .001) {
        float t = floor(time * 48);
        float2 band = float2(floor(uv.y * 22), t);
        float2 slice = float2(floor(uv.y * 80), t + 31);
        float tear = (noise(band + 7) - .5) * (6 + 27 * step(.53f, noise(band)))
                   + (noise(slice + 3) - .5) * 19 * step(.72f, noise(slice));
        warp += glitch * float2(tear + 1.6 * sin(time * 87), 1.7 * cos(time * 73));
        float line = noise(float2(floor(position.y * 2), t));
        float snow = noise(floor(position * 2) + t);
        interference = glitch * snow * (.045 + step(.966f, line) * float3(.22, .85, .9));
    }

    // Gentle phosphor-cell quantization in point space (1.5pt x 2.0pt = 3x4 Retina px cells).
    float2 cellPt = float2(1.5f, 2.0f);
    float2 rawP = position + clamp(warp, float2(-22, -13), float2(22, 13));
    float2 snappedP = (floor(rawP / cellPt) + .5f) * cellPt;
    float2 p = mix(rawP, snappedP, saturate(max(scanline, grille)) * .28f * (1.f - saturate(glitch)));

    // Reserve the outer taps within SwiftUI's 28 x 14 point sample budget.
    float2 split = float2(min(6.f, aberration * size.x * (.16 + glitch) + 3 * glitch), 0);
    half4 cyan = layer.sample(p - split);
    float3 rgb = float3(layer.sample(p + split).r, mix(float(layer.sample(p).g), float(cyan.g), glitch), cyan.b);
    if (bloom > 0) {
        float2 d = float2(1.0f, 0.0f);
        float3 glow = float3((layer.sample(p + d) + layer.sample(p - d)
                            + layer.sample(p + d.yx) + layer.sample(p - d.yx)).rgb) * .25;
        rgb += bloom * glow * smoothstep(.22f, .80f, max3(glow.r, glow.g, glow.b));
    }

    // Energy-preserving phosphor luminance gain.
    rgb = (rgb + interference) * (1.f + .26f * scanline + .22f * grille);

    // Dynamic electron-beam scanline profile on a 2.0pt (4 Retina px) phosphor row pitch.
    float2 px = position * 2.f;
    float luma = dot(saturate(rgb), float3(.299f, .587f, .114f));
    float rowPhase = fract(px.y / 4.f);
    float beamDist = abs(rowPhase - .5f) * 2.f;
    float beamWidth = mix(.48f, .86f, luma);
    float lines = mix(1.f - scanline, 1.f, smoothstep(1.f, beamWidth * .35f, beamDist));

    // Staggered slot-mask RGB phosphor triad bricks (3px RGB subpixels x 4px staggered cells).
    float triad = floor(px.x / 3.f);
    uint sub = uint(px.x - triad * 3.f) % 3;
    float3 triadMask = float3(sub == 0 ? 1.18f : .62f, sub == 1 ? 1.18f : .62f, sub == 2 ? 1.18f : .62f);
    float slotY = fract((px.y + fmod(triad, 2.f) * 2.f) / 4.f);
    float brickGap = smoothstep(0.f, .16f, slotY) * smoothstep(1.f, .82f, slotY);
    float3 mask = mix(float3(1.f), triadMask * mix(.76f, 1.06f, brickGap), grille);

    rgb *= mask * lines * (1.f - vignette * dot(c, c) * .5f);
    return half4(half3(saturate(rgb) * bezel), 1);
}
