#pragma clang diagnostic ignored "-Wmissing-prototypes"
#pragma clang diagnostic ignored "-Wmissing-braces"

#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

template<typename T, size_t Num>
struct spvUnsafeArray
{
    T elements[Num ? Num : 1];

    thread T& operator [] (size_t pos) thread
    {
        return elements[pos];
    }
    constexpr const thread T& operator [] (size_t pos) const thread
    {
        return elements[pos];
    }

    device T& operator [] (size_t pos) device
    {
        return elements[pos];
    }
    constexpr const device T& operator [] (size_t pos) const device
    {
        return elements[pos];
    }

    constexpr const constant T& operator [] (size_t pos) const constant
    {
        return elements[pos];
    }

    threadgroup T& operator [] (size_t pos) threadgroup
    {
        return elements[pos];
    }
    constexpr const threadgroup T& operator [] (size_t pos) const threadgroup
    {
        return elements[pos];
    }
};

struct UIQuad
{
    float4 rect;
    float4 uv;
    uint color;
    uint border_color;
    float corner_radius;
    float border_width;
    uint clip_index;
    uint flags;
    float2 axis;
};

struct UIQuad_1
{
    float4 rect;
    float4 uv;
    uint color;
    uint border_color;
    float corner_radius;
    float border_width;
    uint clip_index;
    uint flags;
    float2 axis;
};

struct QuadBuf
{
    UIQuad_1 quads[1];
};

struct Push
{
    float2 screen_size;
    float2 atlas_texel;
    float2 origin;
};

constant spvUnsafeArray<float2, 4> _114 = spvUnsafeArray<float2, 4>({ float2(1.0, 0.0), float2(1.0), float2(0.0), float2(0.0, 1.0) });

struct ui_vert_out
{
    float2 out_pixel_pos [[user(locn0)]];
    float2 out_local_pos [[user(locn1)]];
    float2 out_half_size [[user(locn2)]];
    float2 out_uv [[user(locn3)]];
    float4 out_color [[user(locn4)]];
    float4 out_border_color [[user(locn5)]];
    float2 out_shape [[user(locn6)]];
    uint out_clip_index [[user(locn7)]];
    uint out_flags [[user(locn8)]];
    float4 gl_Position [[position]];
};

static inline __attribute__((always_inline))
float4 unpack_srgb_rgba(thread const uint& _packed)
{
    float4 c = unpack_unorm4x8_to_float(_packed);
    bool3 lo = c.xyz <= float3(0.040449999272823333740234375);
    float3 hi_lin = powr((c.xyz + float3(0.054999999701976776123046875)) / float3(1.05499994754791259765625), float3(2.400000095367431640625));
    float3 lo_lin = c.xyz / float3(12.9200000762939453125);
    return float4(select(hi_lin, lo_lin, lo), c.w);
}

vertex ui_vert_out ui_vert(const device QuadBuf& _69 [[buffer(0)]], constant Push& pc [[buffer(1)]], uint gl_InstanceIndex [[instance_id]], uint gl_VertexIndex [[vertex_id]])
{
    ui_vert_out out = {};
    UIQuad q;
    q.rect = _69.quads[int(gl_InstanceIndex)].rect;
    q.uv = _69.quads[int(gl_InstanceIndex)].uv;
    q.color = _69.quads[int(gl_InstanceIndex)].color;
    q.border_color = _69.quads[int(gl_InstanceIndex)].border_color;
    q.corner_radius = _69.quads[int(gl_InstanceIndex)].corner_radius;
    q.border_width = _69.quads[int(gl_InstanceIndex)].border_width;
    q.clip_index = _69.quads[int(gl_InstanceIndex)].clip_index;
    q.flags = _69.quads[int(gl_InstanceIndex)].flags;
    q.axis = _69.quads[int(gl_InstanceIndex)].axis;
    float2 corner = _114[int(gl_VertexIndex)];
    if ((q.flags & 64u) != 0u)
    {
        corner.y += ((1.0 - corner.y) * mix(q.uv.z, q.uv.w, corner.x));
        out.out_color = mix(unpack_unorm4x8_to_float(q.color), unpack_unorm4x8_to_float(q.border_color), float4(dot(corner, q.uv.xy)));
    }
    else
    {
        uint param = q.color;
        out.out_color = unpack_srgb_rgba(param);
    }
    float2 pos = q.rect.xy + (corner * q.rect.zw);
    float2 local = (corner - float2(0.5)) * q.rect.zw;
    if ((q.flags & 32u) != 0u)
    {
        float2 axis = q.axis;
        if ((q.flags & 256u) != 0u)
        {
            local += (corner - float2(0.5));
        }
        pos = (q.rect.xy + (q.rect.zw * 0.5)) + (float2x2(float2(axis), float2(float2(-axis.y, axis.x))) * local);
    }
    float2 ndc = (((pos - pc.origin) / pc.screen_size) * 2.0) - float2(1.0);
    out.gl_Position = float4(ndc, 0.0, 1.0);
    out.out_pixel_pos = pos;
    out.out_half_size = q.rect.zw * 0.5;
    out.out_local_pos = local;
    float2 tap = corner;
    if ((q.flags & 4u) != 0u)
    {
        uint turns = (q.flags >> uint(3)) & 3u;
        if (turns == 1u)
        {
            tap = float2(corner.y, 1.0 - corner.x);
        }
        if (turns == 2u)
        {
            tap = float2(1.0) - corner;
        }
        if (turns == 3u)
        {
            tap = float2(1.0 - corner.y, corner.x);
        }
    }
    out.out_uv = mix(q.uv.xy, q.uv.zw, tap);
    if ((q.flags & 516u) == 0u)
    {
        out.out_uv *= pc.atlas_texel;
    }
    out.out_border_color = float4(0.0);
    if (q.border_width > 0.0)
    {
        uint param_1 = q.border_color;
        out.out_border_color = unpack_srgb_rgba(param_1);
    }
    out.out_shape = float2(q.corner_radius, q.border_width);
    if ((q.flags & 2u) != 0u)
    {
        out.out_shape.x = (q.uv.w - q.uv.y) * pc.atlas_texel.y;
    }
    out.out_clip_index = q.clip_index;
    if ((q.flags & 128u) != 0u)
    {
        out.out_border_color = q.uv;
    }
    out.out_flags = q.flags;
    out.gl_Position.y = -(out.gl_Position.y);    // Invert Y-axis for Metal
    return out;
}
