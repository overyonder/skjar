#version 450

struct UIQuad {
	vec4  rect;
	vec4  uv;
	uint  color;
	uint  border_color;
	float corner_radius;
	float border_width;
	uint  clip_index;
	uint  flags;
	vec2  axis;
};

layout(std430, set = 0, binding = 0) readonly buffer QuadBuf {
	UIQuad quads[];
};

layout(push_constant) uniform Push {
	vec2 screen_size;
	vec2 atlas_texel;
	vec2 origin;
} pc;

layout(location = 0) out vec2      out_pixel_pos;
layout(location = 1) out vec2      out_local_pos;
layout(location = 2) out vec2      out_half_size;
layout(location = 3) out vec2      out_uv;
layout(location = 4) out vec4      out_color;
layout(location = 5) out vec4      out_border_color;
layout(location = 6) out vec2      out_shape;
layout(location = 7) flat out uint out_clip_index;
layout(location = 8) flat out uint out_flags;

// A clockwise strip with the shared diagonal from (0,0) to (1,1).
const vec2 CORNERS[4] = vec2[](
	vec2(1.0, 0.0), vec2(1.0, 1.0),
	vec2(0.0, 0.0), vec2(0.0, 1.0)
);

vec4 unpack_srgb_rgba(uint packed) {
	vec4 c = unpackUnorm4x8(packed);
	bvec3 lo = lessThanEqual(c.rgb, vec3(0.04045));
	vec3 hi_lin = pow((c.rgb + 0.055) / 1.055, vec3(2.4));
	vec3 lo_lin = c.rgb / 12.92;
	return vec4(mix(hi_lin, lo_lin, lo), c.a);
}

void main() {
	UIQuad q = quads[gl_InstanceIndex];
	vec2 corner = CORNERS[gl_VertexIndex];
	if ((q.flags & 64u) != 0u) {
		// An area graph can lower the top two corners independently.
		// Interpolate in sRGB for exact picker channel values.
		corner.y += (1.0 - corner.y) * mix(q.uv.z, q.uv.w, corner.x);
		out_color = mix(unpackUnorm4x8(q.color),
		                unpackUnorm4x8(q.border_color),
		                dot(corner, q.uv.xy));
	} else {
		out_color = unpack_srgb_rgba(q.color);
	}

	vec2 pos = q.rect.xy + corner * q.rect.zw;
	vec2 local = (corner - 0.5) * q.rect.zw;
	if ((q.flags & 32u) != 0u) {
		vec2 axis = q.axis;
		// Cover the outer half of the distance field on a thin line.
		if ((q.flags & 256u) != 0u) local += corner - 0.5;
		pos = q.rect.xy + 0.5 * q.rect.zw
		    + mat2(axis, vec2(-axis.y, axis.x)) * local;
	}
	vec2 ndc = ((pos - pc.origin) / pc.screen_size) * 2.0 - 1.0;
	gl_Position = vec4(ndc, 0.0, 1.0);

	out_pixel_pos    = pos;
	out_half_size    = q.rect.zw * 0.5;
	out_local_pos    = local;
	vec2 tap = corner;
	if ((q.flags & 4u) != 0u) {
		uint turns = (q.flags >> 3) & 3u;
		if (turns == 1u) tap = vec2(corner.y, 1.0 - corner.x);
		if (turns == 2u) tap = vec2(1.0) - corner;
		if (turns == 3u) tap = vec2(1.0 - corner.y, corner.x);
	}
	out_uv = mix(q.uv.xy, q.uv.zw, tap);
	if ((q.flags & 516u) == 0u) out_uv *= pc.atlas_texel;
	out_border_color = vec4(0);
	if (q.border_width > 0.0) {
		out_border_color = unpack_srgb_rgba(q.border_color);
	}
	out_shape        = vec2(q.corner_radius, q.border_width);
	if ((q.flags & 2u) != 0u) {
		out_shape.x = (q.uv.w - q.uv.y) * pc.atlas_texel.y;
	}
	out_clip_index   = q.clip_index;
	if ((q.flags & 128u) != 0u) out_border_color = q.uv;
	out_flags        = q.flags;
}
