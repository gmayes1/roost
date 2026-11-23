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
