#pragma clang diagnostic ignored "-Wmissing-prototypes"

#include <metal_stdlib>
#include <simd/simd.h>

using namespace metal;

struct ClipBuf
{
    float4 clips[1];
};

struct ui_frag_out
{
    float4 out_color [[color(0)]];
};

struct ui_frag_in
{
    float2 in_pixel_pos [[user(locn0)]];
    float2 in_local_pos [[user(locn1)]];
    float2 in_half_size [[user(locn2)]];
    float2 in_uv [[user(locn3)]];
    float4 in_color [[user(locn4)]];
    float4 in_border_color [[user(locn5)]];
    float2 in_shape [[user(locn6)]];
    uint in_clip_index [[user(locn7)]];
    uint in_flags [[user(locn8)]];
};

static inline __attribute__((always_inline))
float sd_rounded_box(thread const float2& p, thread const float2& b, thread const float& r)
{
    float rad = fast::min(r, fast::min(b.x, b.y));
    float2 q = abs(p) - (b - float2(rad));
    return (length(fast::max(q, float2(0.0))) + fast::min(fast::max(q.x, q.y), 0.0)) - rad;
}

fragment ui_frag_out ui_frag(ui_frag_in in [[stage_in]], const device ClipBuf& _57 [[buffer(1)]], texture2d<float> font_atlas [[texture(2)]], texture2d<float> pictures [[texture(3)]], sampler font_atlasSmplr [[sampler(2)]], sampler picturesSmplr [[sampler(3)]])
{
    ui_frag_out out = {};
    float4 clip = _57.clips[in.in_clip_index];
    bool _74 = in.in_pixel_pos.x < clip.x;
    bool _83;
    if (!_74)
    {
        _83 = in.in_pixel_pos.y < clip.y;
    }
    else
    {
        _83 = _74;
    }
    bool _96;
    if (!_83)
    {
        _96 = in.in_pixel_pos.x >= (clip.x + clip.z);
    }
    else
    {
        _96 = _83;
    }
    bool _109;
    if (!_96)
    {
        _109 = in.in_pixel_pos.y >= (clip.y + clip.w);
    }
    else
    {
        _109 = _96;
    }
    if (_109)
    {
        discard_fragment();
    }
    if ((in.in_flags & 4u) != 0u)
    {
        float4 col = pictures.sample(picturesSmplr, in.in_uv) * in.in_color;
        if (in.in_shape.x > 0.0)
        {
            float2 param = in.in_local_pos;
            float2 param_1 = in.in_half_size;
            float param_2 = in.in_shape.x;
            float d = sd_rounded_box(param, param_1, param_2);
            float outer_a = 1.0 - smoothstep(-0.5, 0.5, d);
            if (outer_a <= 0.00200000009499490261077880859375)
            {
                discard_fragment();
            }
            col.w *= outer_a;
        }
        out.out_color = col;
        return out;
    }
    if ((in.in_flags & 2u) != 0u)
    {
        float2 step_uv = float2(0.0, in.in_shape.x);
        float3 rgb = float3(font_atlas.sample(font_atlasSmplr, in.in_uv).x, font_atlas.sample(font_atlasSmplr, (in.in_uv + step_uv)).x, font_atlas.sample(font_atlasSmplr, (in.in_uv + (step_uv * 2.0))).x);
        float3 linear = select(powr((rgb + float3(0.054999999701976776123046875)) / float3(1.05499994754791259765625), float3(2.400000095367431640625)), rgb / float3(12.9200000762939453125), rgb <= float3(0.040449999272823333740234375));
        out.out_color = float4(linear, in.in_color.w);
        return out;
    }
    if ((in.in_flags & 1u) != 0u)
    {
        float cov = font_atlas.sample(font_atlasSmplr, in.in_uv).x;
        if (cov <= 0.00200000009499490261077880859375)
        {
            discard_fragment();
        }
        float alpha = powr(cov, 0.7799999713897705078125) * in.in_color.w;
        out.out_color = float4(in.in_color.xyz, alpha);
        return out;
    }
    if ((in.in_flags & 64u) != 0u)
    {
        float3 c = in.in_color.xyz;
        float3 linear_1 = select(powr((c + float3(0.054999999701976776123046875)) / float3(1.05499994754791259765625), float3(2.400000095367431640625)), c / float3(12.9200000762939453125), c <= float3(0.040449999272823333740234375));
        out.out_color = float4(linear_1, in.in_color.w);
        return out;
    }
    if ((in.in_flags & 128u) != 0u)
    {
        float2 p = in.in_local_pos;
        float4 v = in.in_border_color;
        float a = (v.x * p.y) - (v.y * p.x);
        float b = (p.x * v.w) - (p.y * v.z);
        float _332;
        if (in.in_shape.y > 1.0)
        {
            _332 = 1.0;
        }
        else
        {
            float _339;
            if (in.in_shape.y > 0.0)
            {
                _339 = fast::max(a, b);
            }
            else
            {
                _339 = fast::min(a, b);
            }
            _332 = _339;
        }
        float sweep = _332;
        float t = 0.5 * in.in_shape.x;
        float ring = t - abs(length(p) - (in.in_half_size.x - t));
        float alpha_1 = smoothstep(-0.5, 0.5, fast::min(ring, sweep));
        out.out_color = float4(in.in_color.xyz, in.in_color.w * alpha_1);
        return out;
    }
    float radius = in.in_shape.x;
    float border = in.in_shape.y;
    if ((radius <= 0.0) && (border <= 0.0))
    {
        out.out_color = in.in_color;
        return out;
    }
    float2 param_3 = in.in_local_pos;
    float2 param_4 = in.in_half_size;
    float param_5 = radius;
    float d_1 = sd_rounded_box(param_3, param_4, param_5);
    float outer_a_1 = 1.0 - smoothstep(-0.5, 0.5, d_1);
    if ((in.in_flags & 256u) != 0u)
    {
        outer_a_1 = fast::clamp(0.5 - d_1, 0.0, fast::min(1.0, in.in_half_size.y * 2.0));
    }
    if (outer_a_1 <= 0.00200000009499490261077880859375)
    {
        discard_fragment();
    }
    float4 col_1 = in.in_color;
    if (border > 0.0)
    {
        float inner_a = 1.0 - smoothstep(-0.5, 0.5, d_1 + border);
        col_1 = mix(in.in_border_color, in.in_color, float4(inner_a));
    }
    out.out_color = float4(col_1.xyz, col_1.w * outer_a_1);
    return out;
}
