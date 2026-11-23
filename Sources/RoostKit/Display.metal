#include <metal_stdlib>
using namespace metal;

struct QuadUniforms {
    float4 rect;
    float2 viewport;
    uint nearest;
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

fragment float4 quadFragment(QuadOut in [[stage_in]],
                             texture2d<float> image [[texture(0)]],
                             constant QuadUniforms &u [[buffer(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    constexpr sampler sharp(filter::nearest, address::clamp_to_edge);
    return u.nearest ? image.sample(sharp, in.uv) : image.sample(smooth, in.uv);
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
