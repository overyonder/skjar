/*
Immediate-mode 2D quad emitter and minimal widget primitives.

Emits flat `gpu.UI_Quad` and `headless.Rect` arrays per frame
with no retained widget tree.
*/
package skjar

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:time"
import "core:unicode/utf8"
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
	using frame: headless.Frame,
	motion:      Motion,
	theme:       Theme,
	glyph_scale: f32,
	quads:       [dynamic]gpu.UI_Quad,
	font:        ^Mono_Font,
	density:     [2]f32, // device pixels per unit
	pixel:       [2]f32, // logical size of one pixel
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
	delete(ctx.quads)
	headless.destroy_frame(&ctx.frame)
	ctx^ = {}
}

/*
Use the exact buffer dimensions after fractional-scale rounding.
Layout, clipping and pointer input stay in surface coordinates.
*/
begin_frame :: proc(
	ctx: ^Context,
	win: ^platform.Window,
	input: ^headless.Input,
) {
	set_palette(&ctx.theme, win.appearance.scheme == .Light)
	clear(&ctx.quads)
	headless.begin_frame(
		&ctx.frame,
		input,
		f32(win.width),
		f32(win.height),
		time.tick_now(),
	)
	ctx.motion.sequence += 1
	ctx.motion.scene = 0
	width, height := platform.buffer_size(win)
	ctx.density = {
		f32(width) / ctx.width,
		f32(height) / ctx.height,
	}
	ctx.pixel = 1 / ctx.density
	ctx.glyph_scale = 1
}

/*
Returns the emitted quad and clip slices for `gpu.draw_frame`.
*/
end_frame :: proc(
	ctx: ^Context,
	renderer: ^gpu.Renderer,
) -> (
	quads: []gpu.UI_Quad,
	clips: []headless.Rect,
) {
	renderer.clear_color = ctx.theme.clear
	return ctx.quads[:], ctx.clips[:]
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
	count := max(
		1,
		int(math.ceil(max(abs(end_x - x), abs(end_y - y)))),
	)
	for i in 0 ..= count {
		t := f32(i) / f32(count)
		left := x + (end_x - x) * t - width / 2
		top := y + (end_y - y) * t - width / 2
		push_rect(
			ctx,
			left,
			top,
			width,
			width,
			color,
			width / 2,
		)
	}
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
) {
	font := ctx.font
	if font == nil || len(text) == 0 {
		return
	}

	cw := font.cell_w
	max_chars := utf8.rune_count_in_string(text)
	add_ellipsis := false
	if max_w > 0 {
		fit := int(math.floor(max_w / cw))
		if fit <= 0 {
			return
		}
		if fit < max_chars {
			if fit >= 4 {
				max_chars = fit - 3
				add_ellipsis = true
			} else {
				max_chars = fit
			}
		}
	}

	col := gpu.pack_hex(color_hex)
	clip_idx := headless.current_clip_idx(&ctx.frame)
	pen_x := x
	base_y := y + font.ascent

	for ch in text {
		if max_chars == 0 do break
		emit_glyph(ctx, font, ch, pen_x, base_y, col, clip_idx)
		pen_x += cw
		max_chars -= 1
	}
	if add_ellipsis {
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
}

@(private = "file")
emit_glyph :: proc(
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

push_glyph :: proc(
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
	x := math.round(pen_x * ctx.density.x + g.off_x * k)
	y := math.round(base_y * ctx.density.y + g.off_y * k)
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {
				x * ctx.pixel.x,
				y * ctx.pixel.y,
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
