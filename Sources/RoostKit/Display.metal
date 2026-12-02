#include <metal_stdlib>
using namespace metal;

struct QuadUniforms {
    float4 rect;
    float2 viewport;
};

struct QuadOut {
    float4 position [[position]];
    float2 uv;
};

vertex QuadOut quadVertex(uint vid [[vertex_id]], constant QuadUniforms &u [[buffer(0)]]) {
    float2 corner = float2(vid & 1, vid >> 1);
    float2 pixel = u.rect.xy + corner * u.rect.zw;
    float2 ndc = pixel / u.viewport * float2(2.0, -2.0) + float2(-1.0, 1.0);
    QuadOut out;
    out.position = float4(ndc, 0.0, 1.0);
    out.uv = corner;
    return out;
}

// One filter for every zoom, so nothing pops as the scale changes.
// Magnified, each source pixel stays a crisp square with only its edges antialiased.
// Shrunk, the footprint of the output pixel is averaged with up to 4×4 bilinear taps, so text doesn't shimmer
// while the screen pans or zooms.
fragment float4 screenFragment(QuadOut in [[stage_in]], texture2d<float> image [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 size = float2(image.get_width(), image.get_height());
    float2 texel = in.uv * size;
    float2 footprint = max(fwidth(texel), float2(1e-4));

    if (all(footprint <= 1.0)) {
        float2 p = texel - 0.5;
        float2 base = floor(p);
        float2 f = saturate((p - base - 0.5) / footprint + 0.5);
        return image.sample(s, (base + 0.5 + f) / size);
    }

    int2 taps = clamp(int2(ceil(footprint * 0.5)), int2(1), int2(4));
    float4 sum = 0.0;
    for (int y = 0; y < taps.y; y++) {
        for (int x = 0; x < taps.x; x++) {
            float2 offset = (float2(x, y) + 0.5) / float2(taps) - 0.5;
            sum += image.sample(s, (texel + offset * footprint) / size);
        }
    }
    return sum / float(taps.x * taps.y);
}

fragment float4 ycbcrFragment(QuadOut in [[stage_in]],
                              texture2d<float> luma [[texture(0)]],
                              texture2d<float> chroma [[texture(1)]]) {
    constexpr sampler s(filter::nearest, address::clamp_to_edge);
    float y = luma.sample(s, in.uv).r;
    float2 c = chroma.sample(s, in.uv).rg - 0.5;
    float r = y + 1.5748 * c.y;
    float g = y - 0.1873 * c.x - 0.4681 * c.y;
    float b = y + 1.8556 * c.x;
    return float4(saturate(float3(r, g, b)), 1.0);
}
