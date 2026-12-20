/*
Immediate-mode 2D quad emitter and minimal widget primitives.

Emits flat `gpu.UI_Quad` and `headless.Rect` arrays per frame
with no retained widget tree.
*/
package skjar

import "core:fmt"
import "core:math"
import "core:simd"
import "core:slice"
import "core:strconv"
import "core:time"
import "gpu"
import "headless"
import "platform"

comma :: proc(value: int) -> string {
	storage: [24]u8
	digits := strconv.write_int(storage[:], i64(value), 10)
	if len(digits) <= 3 do return fmt.tprint(value)
	separators := (len(digits) - int(value < 0) - 1) / 3
	out := make(
		[]u8,
		len(digits) + separators,
		context.temp_allocator,
	)
	at := 0
	for ch, i in transmute([]u8)digits {
		if i > int(value < 0) && (len(digits) - i) % 3 == 0 {
			out[at] = ','
			at += 1
		}
		out[at] = ch
		at += 1
	}
	return string(out)
}

// ==============================================================
// Immediate-mode frame context
// ==============================================================

/*
Per-frame immediate-mode draw buffer and input handle.
Reuses backing slices across frames so steady-state redraws do
zero heap allocations.
*/
Context :: struct {
	using frame:        headless.Frame,
	sequence, dragging: u64,
	motion:             Motion,
	theme:              Theme,
	glyph_scale:        f32,
	quads:              [dynamic]gpu.UI_Quad,
	scratch:            [dynamic]gpu.UI_Quad,
	font:               ^Mono_Font,
	owns_font:          bool,
	window:             ^Window,
	text_target:        uintptr,
	text_password:      bool,
	controller:         ^Controller,
	lines:              [dynamic]string,
	density:            [2]f32, // device pixels per unit
	pixel:              [2]f32, // logical size of one pixel
}

// Upload each sheet once. Ordinary resizes reuse the GPU copy.
configure_renderer :: proc(
	r: ^gpu.Renderer,
	win: ^platform.Window,
	pixels: [dynamic]u8,
) -> bool {
	defer delete(pixels)
	win.resized = false
	win.needs_redraw = true
	if r.win == nil {
		if !gpu.init_renderer(r, win, ATLAS_WIDTH, pixels[:]) {
			return false
		}
	} else if !gpu.resize_renderer(r, pixels[:]) {
		return false
	}
	return true
}

/*
Pre-allocates reusable quad and clip storage once at startup.
*/
init_context :: proc(ctx: ^Context, font: ^Mono_Font) {
	ctx^ = Context {
		frame = {
			zoom = {percent = 100, scale = 1},
			clips = make([dynamic]headless.Rect, 0, 32),
		},
		quads = make([dynamic]gpu.UI_Quad, 0, 8192),
		font = font,
	}
	ctx.theme.dirty = true
	set_palette(&ctx.theme, false)
}

/*
Frees the reusable quad and clip buffers.
*/
destroy_context :: proc(ctx: ^Context) {
	restore_quads(ctx)
	delete(ctx.quads)
	delete(ctx.lines)
	if ctx.owns_font {
		destroy_mono_font(ctx.font)
		free(ctx.font)
	}
	headless.destroy_frame(&ctx.frame)
	ctx^ = {}
}

// Detach the borrowed slice before submission, an abandoned frame
// or destruction. Only the CPU allocation belongs to this context.
@(private = "file")
restore_quads :: #force_inline proc(ctx: ^Context) {
	if raw_data(ctx.scratch) != nil do ctx.quads, ctx.scratch = ctx.scratch, nil
}

@(private)
borrow_quads :: #force_inline proc(
	ctx: ^Context,
	dst: []gpu.UI_Quad,
) {
	ctx.scratch = ctx.quads
	ctx.quads = slice.into_dynamic(dst)
}

/*
Pass the renderer to emit directly into an idle frame slot. Omit it
for offscreen measurement or if CPU code needs to read the geometry.
Use the exact buffer dimensions after fractional-scale rounding.
Layout, clipping and pointer input stay in surface coordinates.
*/
begin_frame :: proc(
	ctx: ^Context,
	win: ^platform.Window,
	input: ^headless.Input,
	r: ^gpu.Renderer = nil,
) {
	width, height := platform.buffer_size(win)
	start_frame(
		ctx,
		input,
		{f32(win.width), f32(win.height)},
		{f32(width), f32(height)},
		time.tick_now(),
		win.appearance.scheme == .Light,
		r,
	)
}

// A zero context lazily owns the default face. To share a baked face,
// pass an initialized context. In both cases destroy_context releases
// the frame's storage without touching a caller-owned face.
frame :: proc(
	ctx: ^Context,
	size: [2]f32,
	input: ^Input,
	now: time.Tick,
) -> ^Frame {
	if raw_data(ctx.quads) == nil &&
	   raw_data(ctx.scratch) == nil {
		font := new(Mono_Font)
		font^ = build_mono_font()
		init_context(ctx, font)
		ctx.owns_font = true
	}
	if ctx.owns_font && ctx.font.scale != ctx.zoom.scale do delete(bake_mono(ctx.font, ctx.zoom.scale))
	start_frame(ctx, input, size, size, now, false, nil)
	return ctx
}

@(private)
start_frame :: #force_inline proc(
	ctx: ^Context,
	input: ^Input,
	size, pixels: [2]f32,
	now: time.Tick,
	light: bool,
	r: ^gpu.Renderer,
) {
	ctx.controller = nil
	set_palette(&ctx.theme, light)
	restore_quads(ctx)
	clear(&ctx.quads)
	if r != nil && raw_data(ctx.quads) != nil {
		if dst := gpu.map_quads(r); dst != nil do borrow_quads(ctx, dst)
	}
	clear(&ctx.lines)
	headless.begin_frame(&ctx.frame, input, size.x, size.y, now)
	ctx.sequence = 0
	when ODIN_OS == .Linux do ctx.text_target, ctx.text_password = 0, false
	ctx.motion.sequence += 1
	ctx.motion.scene = 0
	ctx.density = {pixels.x / ctx.width, pixels.y / ctx.height}
	ctx.pixel = 1 / ctx.density
	ctx.glyph_scale = 1
}

/*
Return the slices for immediate submission to gpu.draw_frame. A mapped
quad slice belongs to the renderer and expires on submission.
*/
end_frame :: proc(
	ctx: ^Context,
	renderer: ^gpu.Renderer,
) -> (
	quads: []gpu.UI_Quad,
	clips: []headless.Rect,
) {
	when ODIN_OS == .Linux {
		if renderer.win != nil do platform.text_input(renderer.win, ctx.text_target, ctx.text_password)
	}
	renderer.clear_color = ctx.theme.clear
	quads = ctx.quads[:]
	restore_quads(ctx)
	return quads, ctx.clips[:]
}

// ==============================================================
// Drawing primitives
// ==============================================================

push_rect :: proc(
	ctx: ^Context,
	x, y, w, h: f32,
	color_hex: u32,
	radius: f32 = 0,
	border_w: f32 = 0,
	border_hex: u32 = 0,
	alpha: u8 = 255,
) {
	if w <= 0 || h <= 0 {
		return
	}
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {x, y, w, h},
			color = gpu.pack_hex(color_hex, alpha),
			border_color = gpu.pack_hex(border_hex, alpha),
			corner_radius = radius,
			border_width = border_w,
			clip_index = headless.current_clip_idx(&ctx.frame),
		},
	)
}

stroke :: proc(
	ctx: ^Context,
	x, y, end_x, end_y: f32,
	color: u32,
	width: f32 = 1.7,
) {
	// Rotate one capsule in the vertex shader. The same rounded-box
	// distance used by buttons gives both ends their round caps.
	if width <= 0 do return
	dx, dy := end_x - x, end_y - y
	length := math.sqrt(dx * dx + dy * dy)
	c, s := f32(1), f32(0)
	if length > 0 do c, s = dx / length, dy / length
	w := length + width
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {
				(x + end_x - w) * 0.5,
				(y + end_y - width) * 0.5,
				w,
				width,
			},
			axis = {c, s},
			color = gpu.pack_hex(color),
			corner_radius = width * 0.5,
			clip_index = headless.current_clip_idx(&ctx.frame),
			flags = gpu.QUAD_FLAG_STROKE,
		},
	)
}

/*
Emits fixed-cell Unicode glyph quads starting at `(x, y)` (top-left
of the text cell). Truncates with `...` when `max_w > 0` and the
string exceeds `max_w`.
*/
push_text :: proc(
	ctx: ^Context,
	x, y: f32,
	text: string,
	color_hex: u32,
	max_w: f32 = 0,
	more := false,
) -> bool {
	font := ctx.font
	if font == nil || len(text) == 0 && !more {
		return false
	}

	cw := font.cell_w
	fit := max(int)
	if max_w > 0 {
		fit = int(max_w / cw)
		if fit <= 0 do return true
	}

	col := gpu.pack_hex(color_hex)
	clip_idx := headless.current_clip_idx(&ctx.frame)
	pen_x := x
	base_y := y + font.ascent

	// Only a clipped label needs an ellipsis. Stop decoding at
	// the first rune outside the box, even for a very long path.
	dots := fit >= (more ? 3 : 4)
	cut, cut_x := -1, x
	truncated := more
	for ch in text {
		if fit == 0 {
			truncated = true
			break
		}
		if fit == 3 do cut, cut_x = len(ctx.quads), pen_x
		emit_glyph(ctx, font, ch, pen_x, base_y, col, clip_idx)
		pen_x += cw
		fit -= 1
	}
	if truncated && dots {
		if cut >= 0 {
			resize(&ctx.quads, cut)
			pen_x = cut_x
		}
		for _ in 0 ..< 3 {
			emit_glyph(
				ctx,
				font,
				'.',
				pen_x,
				base_y,
				col,
				clip_idx,
			)
			pen_x += cw
		}
	}
	return truncated
}

@(private)
emit_glyph :: #force_inline proc(
	ctx: ^Context,
	font: ^Mono_Font,
	ch: rune,
	pen_x: f32,
	base_y: f32,
	color: u32,
	clip_idx: u32,
) {
	if ch <= 32 {
		return
	}
	id: u16
	if int(ch) < len(font.index) do id = font.index[ch]
	push_glyph(
		ctx,
		font.glyphs[id],
		pen_x,
		base_y,
		color,
		clip_idx,
	)
}

push_glyph :: #force_inline proc(
	ctx: ^Context,
	g: Glyph,
	pen_x, base_y: f32,
	color, clip_idx: u32,
) {
	if g.w <= 0 || g.h <= 0 {
		return
	}
	// Snap only the final glyph origin to the device grid.
	// Fractional advances accumulate without per-letter drift.
	k := ctx.glyph_scale
	V :: #simd[2]f32
	p :=
		V{pen_x, base_y} * transmute(V)ctx.density +
		V{g.off_x, g.off_y} * k
	// Bias by the f32 just below 0.5. At a tie the sum rounds to
	// the next integer, but the value just below a tie stays below.
	bias := simd.copysign(V(0.49999997), p)
	origin := transmute([2]f32)simd.trunc(p + bias)
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {
				origin.x * ctx.pixel.x,
				origin.y * ctx.pixel.y,
				g.w * k * ctx.pixel.x,
				g.h * k * ctx.pixel.y,
			},
			uv = {g.u0, g.v0, g.u1, g.v1},
			color = color,
			clip_index = clip_idx,
			flags = gpu.QUAD_FLAG_GLYPH,
		},
	)
}
