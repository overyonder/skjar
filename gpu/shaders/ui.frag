#version 450

layout(std430, set = 0, binding = 1) readonly buffer ClipBuf {
	vec4 clips[];
};

layout(set = 0, binding = 2) uniform sampler2D font_atlas;
layout(set = 0, binding = 3) uniform sampler2D pictures;
layout(set = 0, binding = 4) uniform sampler2D caches;
layout(set = 0, binding = 5) uniform sampler2D blocks;

layout(location = 0) in vec2      in_pixel_pos;
layout(location = 1) in vec2      in_local_pos;
layout(location = 2) in vec2      in_half_size;
layout(location = 3) in vec2      in_uv;
layout(location = 4) in vec4      in_color;
layout(location = 5) in vec4      in_border_color;
layout(location = 6) in vec2      in_shape;
layout(location = 7) flat in uint in_clip_index;
layout(location = 8) flat in uint in_flags;

layout(location = 0) out vec4 out_color;

float sd_rounded_box(vec2 p, vec2 b, float r) {
	float rad = min(r, min(b.x, b.y));
	vec2 q = abs(p) - (b - vec2(rad));
	return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - rad;
}

void main() {
	vec4 clip = clips[in_clip_index];
	if (in_pixel_pos.x < clip.x ||
	    in_pixel_pos.y < clip.y ||
	    in_pixel_pos.x >= clip.x + clip.z ||
	    in_pixel_pos.y >= clip.y + clip.w) {
		discard;
	}

	if ((in_flags & 512u) != 0u) {
		vec4 col = texture(caches, in_uv);
		if (col.a <= 0.002) {
			discard;
		}
		out_color = vec4(min(col.rgb / col.a, vec3(1.0)), col.a) * in_color;
		return;
	}

	if ((in_flags & 4u) != 0u) {
		vec4 col = ((in_flags & 1024u) != 0u ? texture(blocks, in_uv) : texture(pictures, in_uv)) * in_color;
		if (in_shape.x > 0.0) {
			float d = sd_rounded_box(in_local_pos, in_half_size, in_shape.x);
			float outer_a = 1.0 - smoothstep(-0.5, 0.5, d);
			if (outer_a <= 0.002) {
				discard;
			}
			col.a *= outer_a;
		}
		out_color = col;
		return;
	}

	// Previews store three stacked colour planes in the same
	// single-channel texture as the glyphs. The target is sRGB.
	if ((in_flags & 2u) != 0u) {
		vec2 step_uv = vec2(0, in_shape.x);
		vec3 rgb = vec3(texture(font_atlas, in_uv).r,
		                texture(font_atlas, in_uv + step_uv).r,
		                texture(font_atlas, in_uv + 2.0 * step_uv).r);
		vec3 linear = mix(pow((rgb + 0.055) / 1.055, vec3(2.4)),
		                  rgb / 12.92, lessThanEqual(rgb, vec3(0.04045)));
		out_color = vec4(linear, in_color.a);
		return;
	}

	if ((in_flags & 1u) != 0u) {
		float cov = texture(font_atlas, in_uv).r;
		if (cov <= 0.002) {
			discard;
		}
		// Slight gamma lift keeps thin monochrome strokes crisp
		// when alpha-blending in linear space onto a dark surface.
		float alpha = pow(cov, 0.78) * in_color.a;
		out_color = vec4(in_color.rgb, alpha);
		return;
	}

	if ((in_flags & 64u) != 0u) {
		vec3 c = in_color.rgb;
		vec3 linear = mix(pow((c + 0.055) / 1.055, vec3(2.4)),
		                  c / 12.92, lessThanEqual(c, vec3(0.04045)));
		out_color = vec4(linear, in_color.a);
		return;
	}

	// Intersect the ring with two radial half-planes. Their
	// union gives the complementary sector past half a turn.
	if ((in_flags & 128u) != 0u) {
		vec2 p = in_local_pos;
		vec4 v = in_border_color;
		float a = v.x*p.y - v.y*p.x;
		float b = p.x*v.w - p.y*v.z;
		float sweep = in_shape.y > 1.0 ? 1.0 :
		              in_shape.y > 0.0 ? max(a,b) : min(a,b);
		float t = 0.5 * in_shape.x;
		float ring = t - abs(length(p) - (in_half_size.x-t));
		float alpha = smoothstep(-0.5,0.5,min(ring,sweep));
		out_color = vec4(in_color.rgb, in_color.a * alpha);
		return;
	}

	float radius = in_shape.x;
	float border = in_shape.y;

	if (radius <= 0.0 && border <= 0.0) {
		out_color = in_color;
		return;
	}

	float d = sd_rounded_box(in_local_pos, in_half_size, radius);
	float outer_a = 1.0 - smoothstep(-0.5, 0.5, d);
	if ((in_flags & 256u) != 0u)
		outer_a = clamp(0.5 - d, 0.0, min(1.0, in_half_size.y * 2.0));
	if (outer_a <= 0.002) {
		discard;
	}

	vec4 col = in_color;
	if (border > 0.0) {
		float inner_a = 1.0 - smoothstep(-0.5, 0.5, d + border);
		col = mix(in_border_color, in_color, inner_a);
	}
	out_color = vec4(col.rgb, col.a * outer_a);
}
