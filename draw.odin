/*
Immediate-mode 2D quad emitter and minimal widget primitives.

Emits flat `gpu.UI_Quad` and `headless.Rect` arrays per frame
with no retained widget tree.
*/
package skjar

import "base:runtime"
import "core:math"
import "core:simd"
import "core:slice"
import "core:strconv"
import "core:time"
import "gpu"
import "headless"
import "platform"

// A caller drawing a count can lend the digits their space for the
// duration of the draw. 26 bytes fit even a signed 64-bit minimum.
comma :: proc(value: int, buffer: []u8 = nil) -> string {
	if value >= 0 && value < 10 {
		single := "0123456789"
		return single[value:value+1]
	}
	if value > -1000 && value < 1000 && len(buffer) >= 4 {
		return strconv.write_int(buffer, i64(value), 10)
	}
	storage: [20]u8 = ---
	digits := strconv.write_int(storage[:], i64(value), 10)
	separators := (len(digits) - int(value < 0) - 1) / 3
	n := len(digits) + separators
	out := len(buffer) >= n ? buffer[:n] : make([]u8, n, context.temp_allocator)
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
	mapped, spilled:    bool,
	window:             ^Window,
	text_target:        uintptr,
	text_password:      bool,
	controller:         ^Controller,
	renderer:           ^gpu.Renderer,
	lines:              [dynamic]string,
	density:            [2]f32, // device pixels per unit
	pixel:              [2]f32, // logical size of one pixel
	window_buttons:     [platform.Window_Button]headless.Rect,
	window_press:       Maybe(platform.Window_Button), // The window's own button that is held down
}

// The driver can start while the first sheet is being baked. Supply
// the pixels before drawing. Ordinary resizes reuse the GPU copy.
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
	// These grow while the program draws, perhaps with another allocator in use.
	ctx.lines.allocator = context.allocator
	ctx.clip_stack.allocator = context.allocator
	ctx.candidates.allocator = context.allocator
	ctx.surfaces.allocator = context.allocator
	ctx.bar_controls.allocator = context.allocator
	ctx.tab_order.allocator = context.allocator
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
	if raw_data(ctx.scratch) != nil {
		if ctx.spilled {
			delete(ctx.scratch)
			ctx.scratch = nil
			ctx.spilled = false
		} else {
			ctx.quads, ctx.scratch = ctx.scratch, nil
		}
	}
	ctx.mapped = false
}

// Invoked only if a frame exceeds the mapped GPU buffer capacity.
// Spills the used prefix to CPU memory so draw_frame can grow the GPU
// buffers once and return to direct mapped writes on the next frame.
@(private = "file")
quad_spill_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	ctx := (^Context)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		alloc := ctx.scratch.allocator
		if alloc.procedure == nil do alloc = context.allocator
		bytes, err := runtime.mem_alloc_non_zeroed(
			size,
			alignment,
			alloc,
			location,
		)
		if err != nil do return nil, err
		copied := 0
		if old_memory != nil && old_size > 0 {
			used := len(ctx.quads) * size_of(gpu.UI_Quad)
			copied = min(used, min(old_size, size))
			if copied > 0 {
				runtime.mem_copy_non_overlapping(
					raw_data(bytes),
					old_memory,
					copied,
				)
			}
		}
		if (mode == .Alloc || mode == .Resize) && size > copied {
			runtime.mem_zero(
				raw_data(bytes[copied:]),
				size - copied,
			)
		}
		ctx.quads.allocator = alloc
		ctx.mapped = false
		ctx.spilled = true
		return bytes, nil
	case .Free, .Free_All:
		return nil, nil
	}
	return nil, .Mode_Not_Implemented
}

@(private)
borrow_quads :: #force_inline proc(
	ctx: ^Context,
	dst: []gpu.UI_Quad,
) {
	ctx.scratch = ctx.quads
	ctx.quads = slice.into_dynamic(dst)
	ctx.quads.allocator = {
		procedure = quad_spill_proc,
		data      = ctx,
	}
	ctx.mapped = true
	ctx.spilled = false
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
	ctx.reader = win.reader
	if ctx.reader != nil {
		headless.reader_frame(
			ctx.reader, string(win.caption),
			ctx.width, ctx.height, ctx.zoom.scale, ctx.input,
		)
	}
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
	ctx.renderer = r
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
	if renderer.win != nil {
		if ctx.reader != nil {
			headless.publish_reader(ctx.reader)
			ctx.reader = nil
			platform.publish_access(renderer.win)
		}
		platform.set_cursor(renderer.win, ctx.cursor)
		publish_bar(ctx, renderer.win)
		when ODIN_OS == .Linux do platform.text_input(renderer.win, ctx.text_target, ctx.text_password)
	}
	renderer.clear_color = ctx.theme.clear
	quads = ctx.quads[:]
	ctx.renderer = nil
	restore_quads(ctx)
	return quads, ctx.clips[:]
}

// Where the next quad goes: right into the graphics card's buffer. Write all of it.
next_quad :: #force_inline proc(ctx: ^Context) -> ^gpu.UI_Quad {
	if len(ctx.quads) == cap(ctx.quads) do more_quads(ctx)
	raw := (^runtime.Raw_Dynamic_Array)(&ctx.quads)
	raw.len += 1
	return &([^]gpu.UI_Quad)(raw.data)[raw.len - 1]
}

@(private)
more_quads :: #force_no_inline proc(ctx: ^Context) {
	if reserve(&ctx.quads, max(64, 2 * cap(ctx.quads))) != nil do panic("No memory for the next quad")
}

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
	next_quad(ctx)^ = {
		rect = window_rect(ctx, x, y, w, h),
		color = gpu.pack_hex(color_hex, alpha),
		border_color = gpu.pack_hex(border_hex, alpha),
		corner_radius = radius,
		border_width = border_w,
		clip_index = headless.current_clip_idx(&ctx.frame),
	}
}

push_outline :: proc(
	ctx: ^Context,
	x, y, w, h: f32,
	border_w: f32,
	border_hex: u32,
	radius: f32 = 0,
	alpha: u8 = 255,
) {
	if w <= 0 || h <= 0 || border_w <= 0 {
		return
	}
	next_quad(ctx)^ = {
		rect = window_rect(ctx, x, y, w, h),
		color = gpu.pack_hex(border_hex, 0),
		border_color = gpu.pack_hex(border_hex, alpha),
		corner_radius = radius,
		border_width = border_w,
		clip_index = headless.current_clip_idx(&ctx.frame),
	}
}

// Rotate quads emitted before end_rotation clockwise by degrees around (x, y).
// Stages on CPU only while active so unrotated drawing pays zero overhead.
Rotation :: struct {
	first:  int,
	pivot:  [2]f32,
	axis:   [2]f32,
	prefix: [dynamic]gpu.UI_Quad,
}

@(private = "file")
rotate_vec :: #force_inline proc "contextless" (
	axis, v: [2]f32,
) -> [2]f32 {
	return {
		axis.x * v.x - axis.y * v.y,
		axis.y * v.x + axis.x * v.y,
	}
}

begin_rotation :: proc(
	ctx: ^Context,
	x, y, degrees: f32,
) -> (
	r: Rotation,
) {
	if degrees == 0 do return
	if ctx.mapped {
		r.prefix, ctx.quads, ctx.scratch =
			ctx.quads, ctx.scratch, nil
		ctx.mapped = false
		clear(&ctx.quads)
	}
	s, c := math.sincos(degrees * (math.PI / 180))
	r.first = len(ctx.quads)
	r.pivot = ctx.origin + [2]f32{x, y}
	r.axis = {c, s}
	return
}

end_rotation :: proc(ctx: ^Context, r: Rotation) {
	if r.axis == {} do return
	for &q in ctx.quads[r.first:] {
		h := q.rect.zw * 0.5
		c := q.rect.xy + h
		q.rect.xy = r.pivot + rotate_vec(r.axis, c - r.pivot) - h
		if (q.flags & gpu.QUAD_FLAG_ROTATE) != 0 {
			q.axis = rotate_vec(r.axis, q.axis)
		} else {
			q.axis = r.axis
			q.flags |= gpu.QUAD_FLAG_ROTATE
		}
	}
	if raw_data(r.prefix) != nil {
		ctx.scratch, ctx.quads = ctx.quads, r.prefix
		ctx.mapped = true
		append(&ctx.quads, ..ctx.scratch[:])
	}
}

@(private = "file")
CACHE_BAKE_MIN_QUADS :: 64

// Retained geometry or GPU-baked surface for immutable sub-regions.
// Caller owns the storage and releases it with destroy_cache. Large
// regions bake once on the GPU into the renderer's cache atlas and
// replay as a single textured quad; headless or small caches replay
// their CPU quad slice directly.
Cache :: struct {
	area:           headless.Rect,
	clip:           u32,
	clip_rect:      headless.Rect,
	density:        [2]f32,
	glyph_scale:    f32,
	theme_revision: u32,
	quads:          [dynamic]gpu.UI_Quad,
	target:         [dynamic]gpu.UI_Quad,
	gpu_gen:        u32,
	gpu_rect:       [4]i32,
	gpu_alloc:      [2]i32,
	gpu_bounds:     headless.Rect,
	was_mapped:     bool,
	recording:      bool,
	valid:          bool,
	gpu_backed:     bool,
}

destroy_cache :: proc(c: ^Cache) {
	delete(c.quads)
	c^ = {}
}

invalidate_cache :: proc(c: ^Cache) {
	c.valid = false
	c.gpu_backed = false
	clear(&c.quads)
}

@(private = "file")
emit_cached_quad :: #force_inline proc(
	ctx: ^Context,
	c: ^Cache,
	clip: u32,
) {
	inv :: f32(1) / f32(gpu.CACHE_SIDE)
	next_quad(ctx)^ = {
		rect = {
			c.gpu_bounds.x,
			c.gpu_bounds.y,
			c.gpu_bounds.w,
			c.gpu_bounds.h,
		},
		uv = {
			f32(c.gpu_rect[0]) * inv,
			f32(c.gpu_rect[1]) * inv,
			f32(c.gpu_rect[0] + c.gpu_rect[2]) * inv,
			f32(c.gpu_rect[1] + c.gpu_rect[3]) * inv,
		},
		color = gpu.pack_hex(0xffffff),
		clip_index = clip,
		flags = gpu.QUAD_FLAG_CACHE,
	}
}

// Replay cached geometry when bounds, clip, scale and theme match;
// otherwise record into CPU memory until end_cache.
begin_cache :: proc(
	ctx: ^Context,
	c: ^Cache,
	r: headless.Rect,
) -> bool {
	assert(!c.recording)
	// Drawing a retained texture would omit the labels inside it.
	if ctx.reader != nil do return true
	r := r
	r.x += ctx.origin.x
	r.y += ctx.origin.y
	clip := headless.current_clip_idx(&ctx.frame)
	clip_rect := int(clip) < len(ctx.clips) ? ctx.clips[clip] : headless.Rect{}
	if c.valid &&
	   c.area == r &&
	   c.clip_rect == clip_rect &&
	   c.density == ctx.density &&
	   c.glyph_scale == ctx.glyph_scale &&
	   c.theme_revision == ctx.theme.revision {
		if c.gpu_backed {
			if ctx.renderer != nil &&
			   c.gpu_gen == gpu.cache_generation(ctx.renderer) {
				emit_cached_quad(ctx, c, clip)
				return false
			}
		} else if c.clip == clip {
			append(&ctx.quads, ..c.quads[:])
			return false
		}
	}
	c.area, c.clip, c.clip_rect = r, clip, clip_rect
	c.density, c.glyph_scale = ctx.density, ctx.glyph_scale
	c.theme_revision = ctx.theme.revision
	c.target = ctx.quads
	c.was_mapped = ctx.mapped
	c.recording = true
	c.valid = false
	c.gpu_backed = false
	ctx.quads = c.quads
	ctx.mapped = false
	clear(&ctx.quads)
	return true
}

end_cache :: proc(ctx: ^Context, c: ^Cache) {
	if !c.recording do return
	c.quads, ctx.quads = ctx.quads, c.target
	c.target = nil
	ctx.mapped = c.was_mapped
	c.was_mapped = false
	c.recording = false
	c.valid = true
	if ctx.renderer != nil && len(c.quads) >= CACHE_BAKE_MIN_QUADS {
		dx, dy := ctx.density.x, ctx.density.y
		if dx > 0 && dy > 0 {
			px0 := i32(math.floor(c.area.x * dx))
			py0 := i32(math.floor(c.area.y * dy))
			px1 := i32(math.ceil((c.area.x + c.area.w) * dx))
			py1 := i32(math.ceil((c.area.y + c.area.h) * dy))
			pw, ph := px1 - px0, py1 - py0
			origin := [2]f32{f32(px0) / dx, f32(py0) / dy}
			lsize := [2]f32{f32(pw) / dx, f32(ph) / dy}
			rect, alloc, gen, ok := gpu.queue_cache_bake(
				ctx.renderer,
				c.gpu_gen,
				c.gpu_rect,
				c.gpu_alloc,
				pw,
				ph,
				origin,
				lsize,
				c.quads[:],
			)
			if ok {
				c.gpu_rect = rect
				c.gpu_alloc = alloc
				c.gpu_gen = gen
				c.gpu_bounds = {origin.x, origin.y, lsize.x, lsize.y}
				c.gpu_backed = true
				delete(c.quads)
				c.quads = nil
				emit_cached_quad(ctx, c, c.clip)
				return
			}
		}
	}
	append(&ctx.quads, ..c.quads[:])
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
	next_quad(ctx)^ = {
		rect = {
			(x + end_x - w) * 0.5 + ctx.origin.x,
			(y + end_y - width) * 0.5 + ctx.origin.y,
			w,
			width,
		},
		axis = {c, s},
		color = gpu.pack_hex(color),
		corner_radius = width * 0.5,
		clip_index = headless.current_clip_idx(&ctx.frame),
		flags = gpu.QUAD_FLAG_STROKE,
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
	more := false,
) -> bool {
	font := ctx.font
	if font == nil || len(text) == 0 && !more {
		return false
	}

	cw := font.cell_w
	if ctx.reader != nil {
		width := measure_text(font, text)
		if max_w > 0 do width = min(width, max_w)
		headless.read_line(ctx, {x, y, width, font.cell_h}, text)
	}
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
	x := (pen_x + ctx.origin.x) * ctx.density.x
	y := (base_y + ctx.origin.y) * ctx.density.y
	next_quad(ctx)^ = glyph_quad(g, x, y, ctx.glyph_scale, ctx.pixel, color, clip_idx)
}

// Snap only the final glyph origin to the device grid.
// Fractional advances accumulate without per-letter drift.
@(private)
glyph_quad :: #force_inline proc(
	g: Glyph, x, y, k: f32, pixel: [2]f32, color, clip_idx: u32,
) -> gpu.UI_Quad {
	V :: #simd[2]f32
	p := V{x, y} + V{g.off_x, g.off_y} * k
	// Bias by the f32 just below 0.5. At a tie the sum rounds to
	// the next integer, but the value just below a tie stays below.
	bias := simd.copysign(V(0.49999997), p)
	origin := transmute([2]f32)simd.trunc(p + bias)
	return {
		rect = {
			origin.x * pixel.x,
			origin.y * pixel.y,
			g.w * k * pixel.x,
			g.h * k * pixel.y,
		},
		uv = {g.u0, g.v0, g.u1, g.v1},
		color = color,
		clip_index = clip_idx,
		flags = gpu.QUAD_FLAG_GLYPH,
	}
}
