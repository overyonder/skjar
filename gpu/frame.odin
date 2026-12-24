package gpu

import "../headless"

MAX_FRAMES_IN_FLIGHT :: 2
MAX_UI_QUADS         :: #config(SKJAR_QUADS, 65536)
MAX_CLIP_RECTS       :: #config(SKJAR_CLIPS, 256)

QUAD_FLAG_GLYPH    :: u32(1)
QUAD_FLAG_IMAGE    :: u32(2)
QUAD_FLAG_ROTATE   :: u32(32) // bits 3 and 4 hold picture orientation
QUAD_FLAG_GRADIENT :: u32(64)
QUAD_FLAG_ARC      :: u32(128)
QUAD_FLAG_STROKE   :: QUAD_FLAG_ROTATE | u32(256)

PICTURE_SIDE    :: 4096
PICTURE_BUDGET  :: 12 * 1024 * 1024
QUAD_FLAG_RGBA  :: u32(4)
BLOCK_SIDE      :: 4096
QUAD_FLAG_BLOCKS :: u32(1024) // With QUAD_FLAG_RGBA, sample the BC7 texture
CACHE_SIDE      :: 4096
QUAD_FLAG_CACHE :: u32(512)

/*
Single UI primitive (solid rect, rounded bordered box, or R8
font-atlas glyph) packed into 64 bytes matching GLSL `std430`.
*/
UI_Quad :: struct #align (16) {
	rect:          [4]f32, // x, y, w, h in logical units
	uv:            [4]f32, // u0, v0, u1, v1 in atlas texels
	color:         u32,    // packed sRGB RGBA8 fill/glyph
	border_color:  u32,    // packed sRGB RGBA8 border
	corner_radius: f32,    // rounded corner radius in px
	border_width:  f32,    // border thickness in px
	clip_index:    u32,    // index into headless.Rect SSBO
	flags:         u32,    // coverage glyph or RGB image
	axis:          [2]f32, // (cos, sin) for a rotated instance
}
#assert(size_of(UI_Quad) == 64)

#assert(size_of(headless.Rect) == 16)

/*
Packs sRGB 8-bit channels into `0xAABBGGRR` for `unpackUnorm4x8`.

*Does not allocate*
*/
pack_rgba :: proc "contextless" (
	r, g, b: u8,
	a: u8 = 255,
) -> u32 {
	return(
		u32(r) |
		(u32(g) << 8) |
		(u32(b) << 16) |
		(u32(a) << 24) \
	)
}

/*
Packs a `0xRRGGBB` hex literal with optional alpha into `u32`.

*Does not allocate*
*/
pack_hex :: proc "contextless" (rgb: u32, a: u8 = 255) -> u32 {
	r := u8((rgb >> 16) & 0xff)
	g := u8((rgb >> 8) & 0xff)
	b := u8(rgb & 0xff)
	return pack_rgba(r, g, b, a)
}

@(private)
Push_Constants :: struct {
	screen_w: f32,
	screen_h: f32,
	texel_w:  f32,
	texel_h:  f32,
	origin_x: f32,
	origin_y: f32,
}

/*
Outcome of a single `draw_frame` submission.
*/
Frame_Status :: enum u8 {
	Presented, // frame submitted and committed to compositor
	Recreated, // present ring recreated; redraw needed
	Minimized, // zero-sized extent; skipped draw
	Error,     // unrecoverable GPU or presentation failure
}

@(private)
queue_font :: proc(
	r: ^Renderer,
	width: u32,
	pixels: []u8,
) -> bool {
	f: Font_Upload
	if !prepare_font(r, &f, width, pixels) do return false
	r.stream.width = width
	accept_font(r, &f)
	return true
}

picture_room :: proc(r: ^Renderer) -> int {
	if r.stream.count == len(r.stream.regions) do return 0
	return PICTURE_BUDGET - r.stream.bytes
}

// BC7 keeps sixteen pixels in sixteen bytes, so a picture that was compressed
// once goes from the disk to the graphics card unchanged. Its place must begin
// on a whole block. False means that this frame has no room for it left.
blocks_fit :: proc(r: ^Renderer, x, y, w, h: int) -> bool {
	s := &r.stream
	if !r.has_blocks || s.block_count == len(s.block_regions) || x&3 != 0 || y&3 != 0 ||
	   x < 0 || y < 0 || w <= 0 || h <= 0 || x+w > BLOCK_SIDE || y+h > BLOCK_SIDE ||
	   (s.bytes+15)&~int(15) + block_bytes(w, h) > PICTURE_BUDGET {
		return false
	}
	for &region in s.block_regions[:s.block_count] {
		left, top, width, height := picture_bounds(&region)
		if x < left+width && y < top+height && left < x+w && top < y+h do return false
	}
	return true
}

block_bytes :: #force_inline proc "contextless" (w, h: int) -> int {
	return (w+3)/4 * ((h+3)/4) * 16
}

// A pending frame can survive a redraw or surface resize. Don't let two
// copies target the same pixels in a single buffer-to-image operation.
picture_fits :: proc(r: ^Renderer, x, y, w, h: int) -> bool {
	if x < 0 ||
	   y < 0 ||
	   w <= 0 ||
	   h <= 0 ||
	   w > PICTURE_SIDE - x ||
	   h > PICTURE_SIDE - y ||
	   w * h * 4 > picture_room(r) {
		return false
	}
	for &region in r.stream.regions[:r.stream.count] {
		left, top, width, height := picture_bounds(&region)
		if x < left + width &&
		   y < top + height &&
		   left < x + w &&
		   top < y + h {
			return false
		}
	}
	return true
}
