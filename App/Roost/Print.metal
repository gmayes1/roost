#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

static float hash(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float noise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), u.x),
               mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), u.x), u.y);
}

static float grain(float2 p, float seed) {
    float bend = noise(float2(p.x * 0.012 + seed, p.y * 0.05)) * 14.0;
    float rings = sin((p.y + bend) * 0.42 + noise(float2(p.x * 0.02, p.y * 0.2 + seed)) * 5.0);
    float fibre = noise(float2(p.x * 0.05 + seed * 3.0, p.y * 1.7));
    return smoothstep(0.55, 1.0, rings) * 0.6 + smoothstep(0.62, 0.95, fibre) * 0.5;
}

[[ stitchable ]] half4 wallBoards(float2 position, half4 color, float plank) {
    float row = floor(position.x / plank);
    float across = fract(position.x / plank) * plank;
    float2 along = float2(position.y, across + row * 61.0);
    float tone = (hash(float2(row, 7.0)) - 0.5) * 0.07;
    float lines = grain(along, row * 5.3) * 0.075;
    float groove = 1.0 - smoothstep(0.6, 1.8, min(across, plank - across));
    float lip = smoothstep(1.6, 2.2, across) * (1.0 - smoothstep(2.6, 3.8, across));
    float speck = step(0.9965, hash(floor(position * 1.5))) * 0.10;
    half3 painted = color.rgb * half(1.0 + tone - lines) + half(lip * 0.05 + speck);
    painted = mix(painted, color.rgb * half(0.45), half(groove));
    return half4(painted, 1.0) * color.a;
}

[[ stitchable ]] half4 paintedWood(float2 position, half4 color, float seed, float strength) {
    if (color.a < 0.001h) return color;
    float lines = grain(position, seed);
    half3 painted = color.rgb * half(1.0 - lines * strength);
    return half4(min(painted, half3(color.a)), color.a);
}

[[ stitchable ]] float2 handCut(float2 position, float seed, float amount) {
    float2 q = position * 0.045 + seed * 17.0;
    return position + (float2(noise(q), noise(q + 31.7)) - 0.5) * 2.0 * amount;
}

[[ stitchable ]] half4 inkStamp(float2 position, SwiftUI::Layer layer, float seed) {
    half4 ink = layer.sample(position);
    float dry = smoothstep(0.80, 0.92, noise(position * 0.9 + seed * 9.0));
    return ink * half(1.0 - dry * 0.45);
}
