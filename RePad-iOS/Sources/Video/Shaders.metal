#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float2 position;   // NDC (-1..1)
    float2 texCoord;   // Normalized source video UV (0..1)
};

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct RegionUniforms {
    float opacity;
};

vertex VertexOut videoVertex(
    const device VertexIn *vertices [[buffer(0)]],
    uint vid [[vertex_id]]
) {
    VertexOut out;
    out.position = float4(vertices[vid].position, 0.0, 1.0);
    out.texCoord = vertices[vid].texCoord;
    return out;
}

fragment float4 videoFragmentNV12(
    VertexOut in [[stage_in]],
    texture2d<float, access::sample> yTex [[texture(0)]],
    texture2d<float, access::sample> cbcrTex [[texture(1)]],
    constant RegionUniforms &uniforms [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);

    // BT.709 video-range YCbCr -> RGB conversion
    float y = yTex.sample(s, in.texCoord).r;
    float2 cbcr = cbcrTex.sample(s, in.texCoord).rg;

    float yScaled = (y - (16.0 / 255.0)) * (255.0 / 219.0);
    float cb = cbcr.x - 0.5;
    float cr = cbcr.y - 0.5;

    float r = yScaled + 1.5748 * cr;
    float g = yScaled - 0.1873 * cb - 0.4681 * cr;
    float b = yScaled + 1.8556 * cb;

    return float4(saturate(float3(r, g, b)), uniforms.opacity);
}
