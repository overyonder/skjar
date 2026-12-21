// Run the upstream Cranpose scenes with Skjár's glyph atlas, picture
// stream, clips, retained caches, rotations and instanced quads.
// See build.sh for the Rust scene adapter.
package main

import ui "../.."
import "../../gpu"
import "../../headless"
import "../../platform"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"

foreign import scenes "system:scenes"

foreign scenes {
	scene_sizes :: proc(scale, tile_height: ^f32) ---
	open_scene  :: proc() -> rawptr ---
	draw_scene  :: proc(scene: rawptr, w, h, density: f32) -> u32 ---
	close_scene :: proc(scene: rawptr) ---
}

Face :: struct {
	font:              ui.Font,
	block:             ui.Paragraph,
	baseline, leading: f32,
}

// The scene calls synchronously on the main thread. Only the Rust benchmark
// owns the strings. A wrapped title and body survive until their text call.
host: runtime.Context
ctx: ui.Context
renderer: gpu.Renderer
faces: [24]Face
sizes: [3][2001]u8
rotations: [4]ui.Rotation
depth: int
caches: [9]ui.Cache
gauntlet: bool

face_at :: #force_inline proc(em: f32, weight: u8) -> ^Face {
	i := sizes[weight][int(100 * em + 0.5)]
	assert(i > 0)
	return &faces[i]
}

bake :: proc(root: string, scale, tile, density: f32) -> [dynamic]u8 {
	atlas: ui.Atlas
	defer delete(atlas.mask.values)
	n := 0
	for weight in 0 ..< 3 {
		if weight == 2 && gauntlet do continue
		b := ui.mono_bytes
		if weight < 2 {
			name := weight == 0 ? "Regular" : "Bold"
			path := fmt.tprintf("%s/Roboto-%s.ttf", root, name)
			buf, err := os.read_entire_file(path, context.temp_allocator)
			if err != nil do panic(fmt.tprintf("%s %v", path, err))
			b = buf
		}
		// Roboto for the benchmark, the toolkit's mono face for chat code.
		ems := []f32{11, 12, 14, 20, tile * 0.30, tile * 0.26}
		if gauntlet {
			ems = []f32{9 * scale, 10 * scale, 11 * scale, 12 * scale, 11, 9, 13 * scale, 13, 20}
		} else if weight == 2 {
			ems = []f32{11}
		}
		for em, index in ems {
			if gauntlet && (weight == 0 && index >= 6 || weight == 1 && index == 5) do continue
			i := int(100 * em + 0.5)
			if sizes[weight][i] != 0 do continue
			n += 1
			sizes[weight][i] = u8(n)
			f := &faces[n]
			ui.bake_font(&f.font, &atlas, b, em, density, []bool{})
			height := f.font.ascent - f.font.descent
			f.leading = max(1, math.round(height * density)) / density
			if gauntlet && (index == 3 && weight == 0 || index == 6 && weight == 1) {
				f.leading = 1.4 * em
			} else if !gauntlet && em < 10 {
				f.leading = 1.17 * em
			}
			f.baseline = (f.leading - height) * 0.5 + f.font.ascent
		}
	}
	return atlas.pixels
}

@(export)
sk_rotate :: proc "c" (x, y, degrees: f32) {
	context = host
	rotations[depth] = ui.begin_rotation(&ctx, x, y, degrees)
	depth += 1
}

@(export)
sk_pop_rotation :: proc "c" () {
	context = host
	depth -= 1
	ui.end_rotation(&ctx, rotations[depth])
}

@(export)
sk_clip :: proc "c" (x, y, w, h: f32) {
	context = host
	headless.push_clip(&ctx.frame, x, y, w, h)
}

@(export)
sk_pop_clip :: proc "c" () {
	context = host
	headless.pop_clip(&ctx.frame)
}

@(export)
sk_rect :: proc "c" (
	x, y, w, h: f32,
	ink: u32,
	alpha: u8,
	radius: f32,
) {
	context = host
	ui.push_rect(&ctx, x, y, w, h, ink, radius, alpha = alpha)
}

@(export)
sk_upload :: proc "c" (rgba: [^]u8, y, w, h: int) {
	context = host
	if !gpu.queue_picture(&renderer, rgba[:w * h * 4], 0, y, w, h) do panic("picture upload")
}

@(export)
sk_image :: proc "c" (
	x, y, w, h: f32,
	src_y, src_w, src_h: int,
	radius: f32,
) {
	context = host
	ui.push_image(
		&ctx,
		ui.picture_rect(0, src_y, src_w, src_h),
		x,
		y,
		w,
		h,
		radius = radius,
	)
}

@(export)
sk_outline :: proc "c" (x, y, w, h, radius, width: f32, ink: u32) {
	context = host
	ui.push_outline(&ctx, x, y, w, h, width, ink, radius)
}

@(export)
sk_begin_layer :: proc "c" (slot: int, x, y, w, h: f32) -> bool {
	context = host
	return ui.begin_cache(&ctx, &caches[slot], {x, y, w, h})
}

@(export)
sk_end_layer :: proc "c" (slot: int) {
	context = host
	ui.end_cache(&ctx, &caches[slot])
}

@(export)
sk_size :: proc "c" (
	s: [^]u8,
	n: int,
	em: f32,
	weight: u8,
	width: f32,
	result: ^[2]f32,
) {
	context = host
	f := face_at(em, weight)
	value := string(s[:n])
	if width == 0 {
		result^ = {ui.measure_line(&f.font, value), f.leading}
	} else {
		f.block = ui.wrap(&ctx, value, width, &f.font)
		result^ = {width, f32(f.block.count) * f.leading}
	}
}

@(export)
sk_text :: proc "c" (
	x, y, w, h: f32,
	data: [^]u8,
	n: int,
	em: f32,
	weight: u8,
	ink: u32,
	wrap: bool,
) {
	context = host
	f := face_at(em, weight)
	base := y + f.baseline
	if wrap {
		// Chat measures many messages before painting. Patchwork also
		// passes the changing paragraph directly, with no size request.
		if !gauntlet do f.block = ui.wrap(&ctx, string(data[:n]), w, &f.font)
		ui.paragraph(
			&ctx,
			x,
			&base,
			f.block,
			ink,
			f.leading,
			int(h / f.leading + 0.5),
		)
		return
	}
	ui.push_line(&ctx, &f.font, x, base, string(data[:n]), ink)
}

@(export)
sk_path :: proc "c" (
	data: [^][2]f32,
	n: int,
	rgb: u32,
	width, bottom: f32,
) {
	context = host
	points := data[:n]
	if bottom >= 0 do ui.area(&ctx, points, bottom, rgb)
	ui.polyline(&ctx, points, rgb, width)
}

main :: proc() {
	if !run() do os.exit(1)
}

run :: proc() -> bool {
	host = context
	root := os.get_env("PERF_FONTS", context.temp_allocator)
	if root == "" do root = "fonts"
	freeze, _ := strconv.parse_int(
		os.get_env("PERF_FREEZE", context.temp_allocator),
	)
	updates :=
		os.get_env("PERF_UPDATES", context.temp_allocator) ==
		"1"
	limit, _ := strconv.parse_int(
		os.get_env("SKJAR_FRAMES", context.temp_allocator),
	)
	scale, tile: f32
	scene_sizes(&scale, &tile)
	gauntlet = tile == 0
	defer {for &c in caches do ui.destroy_cache(&c)}
	win: platform.Window
	if err := platform.open_window(
		&win,
		"Cranpose",
		"skjar-cranpose",
		1280,
		820,
	); err != .None {
		fmt.eprintln(platform.window_error_string(err))
		return false
	}
	defer platform.close_window(&win)
	ui.init_context(&ctx, nil)
	defer ui.destroy_context(&ctx)
	defer {for &f in faces do ui.destroy_font(&f.font)}
	r := &renderer
	if !ui.configure_renderer(r, &win, bake(root, scale, tile, platform.pixel_scale(&win))) do return false
	defer gpu.destroy_renderer(r)
	scene := open_scene()
	defer close_scene(scene)
	fmt.println(
		gpu.renderer_device_name(r),
		gpu.presentation_name(r),
		win.width,
		win.height,
		win.scale,
	)
	input: headless.Input
	for !win.should_close {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		if win.resized && !ui.configure_renderer(r, &win, nil) do return false
		if win.needs_redraw && win.timing.callback == 0 {
			win.needs_redraw = false
			ui.begin_frame(&ctx, &win, &input, r)
			k := int(
				draw_scene(
					scene,
					ctx.width,
					ctx.height,
					ctx.density.x,
				),
			)
			quads, clips := ui.end_frame(&ctx, r)
			if k == 1 || k == freeze do fmt.println("geometry", k, len(quads), len(clips))
			if updates do fmt.println("PERF update", k)
			headless.reset_input(&input)
			switch gpu.draw_frame(r, quads, clips) {
			case .Error:
				return false
			case .Presented:
				win.needs_redraw = freeze == 0 || k < freeze
			case .Recreated:
				continue
			case .Minimized:
			}
			if limit > 0 && k >= limit do break
		}
		if !platform.wait_events(&win, &input) do return false
	}
	return r.validation_errs == 0
}
