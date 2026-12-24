package skjar

import "core:math"
import "gpu"
import "headless"

// Upload a tile with gpu.queue_picture and keep its location for as long as
// that rectangle is resident in the RGBA texture. Draw one from gpu.queue_blocks
// with fit_blocks.
picture_rect :: proc(x, y, w, h: int) -> Glyph {
	return {
		w = f32(w),
		h = f32(h),
		u0 = f32(x),
		v0 = f32(y),
		u1 = f32(x + w),
		v1 = f32(y + h),
	}
}

push_image :: proc(
	ctx: ^Context,
	g: Glyph,
	x, y, w, h: f32,
	rotation := 0,
	opacity := u8(255),
	radius := f32(0),
) {
	if w <= 0 || h <= 0 || g.w <= 0 || g.h <= 0 do return
	// Inset half a texel to prevent bilinear bleed from adjacent tiles.
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {x, y, w, h},
			uv = [4]f32 {
				g.u0 + 0.5,
				g.v0 + 0.5,
				g.u1 - 0.5,
				g.v1 - 0.5,
			} /
			gpu.PICTURE_SIDE,
			corner_radius = radius,
			clip_index = headless.current_clip_idx(&ctx.frame),
			flags = gpu.QUAD_FLAG_RGBA | u32(rotation & 3) << 3,
			color = gpu.pack_hex(0xffffff, opacity),
		},
	)
}

// A picture from the BC7 texture, as large as the box allows. scale is the number
// of screen pixels in a unit. If the picture was made for this size, each of its
// pixels lands on exactly one of the screen's.
fit_blocks :: proc(ctx: ^Context, g: Glyph, x, y, w, h, scale: f32, opacity := u8(255), radius := f32(0)) {
	if g.w <= 0 || g.h <= 0 || w <= 0 || h <= 0 || scale <= 0 do return
	k := min(w/g.w, h/g.h) * scale
	if abs(k-1) < 0.02 do k = 1
	wide, high := math.round(g.w*k), math.round(g.h*k)
	// When enlarging, the outer pixels would mix with whatever lies beside
	// them in the texture.
	edge := 0.5 * max(0, 1 - 1/k)
	append(&ctx.quads, gpu.UI_Quad {
		rect          = {math.round((x + w/2)*scale - wide/2), math.round((y + h/2)*scale - high/2), wide, high} / scale,
		uv            = [4]f32{g.u0 + edge, g.v0 + edge, g.u1 - edge, g.v1 - edge} / gpu.PICTURE_SIDE,
		corner_radius = radius,
		clip_index    = headless.current_clip_idx(&ctx.frame),
		flags         = gpu.QUAD_FLAG_BLOCKS,
		color         = gpu.pack_hex(0xffffff, opacity),
	})
}

// Static illustrations share the glyph atlas. Store the
// channels in three adjacent planes for the fragment shader.
bake_rgb :: proc(
	atlas: ^Atlas,
	w, h: int,
	pixels: []u8,
) -> Glyph {
	assert(len(pixels) == 3 * w * h)
	g, at := place_glyph(atlas, w, 3 * h, 0, 0)
	for y in 0 ..< h {
		for x in 0 ..< w {
			for c in 0 ..< 3 {
				atlas.pixels[at + (y + c * h) * ATLAS_WIDTH + x] =
					pixels[(y * w + x) * 3 + c]
			}
		}
	}
	g.h = f32(h)
	g.v1 = g.v0 + g.h
	return g
}

push_rgb :: proc(ctx: ^Context, g: Glyph, x, y, w, h: f32) {
	if w <= 0 || h <= 0 || g.w <= 0 || g.h <= 0 do return
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {x, y, w, h},
			uv = {g.u0, g.v0, g.u1, g.v1},
			clip_index = headless.current_clip_idx(&ctx.frame),
			flags = gpu.QUAD_FLAG_IMAGE,
			color = gpu.pack_hex(0xffffff),
		},
	)
}

// The four UV coordinates are in texels of the glyph atlas.
push_mask :: proc(
	ctx: ^Context,
	x, y, w, h: f32,
	uv: [4]f32,
	color: u32,
) {
	if w <= 0 || h <= 0 do return
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {x, y, w, h},
			uv = uv,
			color = gpu.pack_hex(color),
			clip_index = headless.current_clip_idx(&ctx.frame),
			flags = gpu.QUAD_FLAG_GLYPH,
		},
	)
}

fit_image :: proc(
	ctx: ^Context,
	g: Glyph,
	x, y, w, h: f32,
	turns := 0,
	opacity := u8(255),
	fill := false,
	radius := f32(0),
) {
	if g.w <= 0 || g.h <= 0 || w <= 0 || h <= 0 do return
	iw, ih := g.w, g.h
	if turns & 1 != 0 do iw, ih = ih, iw
	k := fill ? max(w / iw, h / ih) : min(w / iw, h / ih)
	sw, sh := math.round(iw * k), math.round(ih * k)
	if fill do headless.push_clip(&ctx.frame, x, y, w, h)
	push_image(
		ctx,
		g,
		x + (w - sw) / 2,
		y + (h - sh) / 2,
		sw,
		sh,
		turns,
		opacity,
		radius,
	)
	if fill do headless.pop_clip(&ctx.frame)
}
