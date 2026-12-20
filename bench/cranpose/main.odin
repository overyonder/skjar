// Run the upstream native-canvas Gauntlet with Skjár's glyph atlas, picture
// stream, clips and instanced quads. See build.sh for the Rust scene adapter.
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

foreign import gauntlet "system:gauntlet"

foreign gauntlet {
	open_scene  :: proc(scale: ^f32, pixels: [^]u8) -> rawptr ---
	draw_scene  :: proc(scene: rawptr, w, h, density: f32) -> u32 ---
	close_scene :: proc(scene: rawptr) ---
}

Pose :: struct {
	axis, shift: [2]f32,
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
faces: [16]Face
sizes: [2][2001]u8
poses: [3]Pose
depth: int

face_at :: #force_inline proc "contextless" (
	em: f32,
	bold: bool,
) -> ^Face {
	return &faces[sizes[int(bold)][int(100 * em + 0.5)]]
}

bake :: proc(root: string, scale, density: f32) -> [dynamic]u8 {
	atlas: ui.Atlas
	defer delete(atlas.mask.values)
	n := 0
	for weight in 0 ..< 2 {
		name := weight == 0 ? "Regular" : "Bold"
		path := fmt.tprintf("%s/Roboto-%s.ttf", root, name)
		b, err := os.read_entire_file(
			path,
			context.temp_allocator,
		)
		if err != nil do panic(fmt.tprintf("%s %v", path, err))
		// The unscaled overlay and header sizes are distinct from the
		// scaled labels on the cards. Bake only the sizes in this scene.
		ems := [?]f32 {
			9 * scale,
			10 * scale,
			11 * scale,
			12 * scale,
			11,
			9,
			13 * scale,
			13,
			20,
		}
		for em, index in ems {
			if weight == 0 && index >= 6 || weight == 1 && index == 5 do continue
			i := int(100 * em + 0.5)
			if sizes[weight][i] != 0 do continue
			n += 1
			sizes[weight][i] = u8(n)
			f := &faces[n]
			ui.bake_font(
				&f.font,
				&atlas,
				b,
				em,
				density,
				[]bool{},
			)
			// Single lines use the face metrics on the device pixel grid.
			// Wrapped titles and bodies have 1.4 em line spacing.
			height := f.font.ascent - f.font.descent
			f.leading =
				max(1, math.round(height * density)) / density
			if index == 3 && weight == 0 ||
			   index == 6 && weight == 1 {
				f.leading = 1.4 * em
			}
			f.baseline =
				(f.leading - height) * 0.5 + f.font.ascent
		}
	}
	return atlas.pixels
}

rotate :: #force_inline proc "contextless" (
	axis, v: [2]f32,
) -> [2]f32 {
	return {
		axis.x * v.x - axis.y * v.y,
		axis.y * v.x + axis.x * v.y,
	}
}

@(export)
sk_rotate :: proc "c" (x, y, degrees: f32) {
	p := poses[depth]
	s, c := math.sincos(degrees * (math.PI / 180))
	a := rotate(p.axis, {c, s})
	point := [2]f32{x, y}
	depth += 1
	poses[depth] = {
		a,
		p.shift + rotate(p.axis, point) - rotate(a, point),
	}
}

@(export)
sk_pop_rotation :: proc "c" () {
	depth -= 1
}

place :: #force_inline proc "contextless" (q: ^gpu.UI_Quad) {
	p := poses[depth]
	h := q.rect.zw * 0.5
	c := q.rect.xy + h
	q.rect.xy = rotate(p.axis, c) + p.shift - h
	q.axis = p.axis
	q.flags |= gpu.QUAD_FLAG_ROTATE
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
	if w <= 0 || h <= 0 do return
	ui.push_rect(&ctx, x, y, w, h, ink, radius, alpha = alpha)
	if depth > 0 do place(&ctx.quads[len(ctx.quads) - 1])
}

@(export)
sk_avatar :: proc "c" (x, y, w, h: f32, tile: int) {
	context = host
	ui.push_image(
		&ctx,
		ui.picture_rect(0, 64 * tile, 64, 64),
		x,
		y,
		w,
		h,
	)
}

@(export)
sk_size :: proc "c" (
	s: [^]u8,
	n: int,
	em: f32,
	bold: bool,
	width: f32,
	result: ^[2]f32,
) {
	context = host
	f := face_at(em, bold)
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
	bold: bool,
	ink: u32,
	wrap: bool,
) {
	context = host
	f := face_at(em, bold)
	base := y + f.baseline
	if wrap {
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
	if depth == 0 {
		ui.push_line(
			&ctx,
			&f.font,
			x,
			base,
			string(data[:n]),
			ink,
		)
		return
	}
	pen := x
	clip := headless.current_clip_idx(&ctx.frame)
	for ch in string(data[:n]) {
		g := ui.letter_of(&f.font, ch)
		if g.w > 0 && g.h > 0 {
			ui.push_glyph(
				&ctx,
				g.glyph,
				pen,
				base,
				gpu.pack_hex(ink),
				clip,
			)
			place(&ctx.quads[len(ctx.quads) - 1])
		}
		pen += g.advance
	}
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
	top := bottom
	for point in points do top = min(top, point.y)
	height := bottom - top
	if height <= 0 do return
	clip := headless.current_clip_idx(&ctx.frame)
	for i in 1 ..< n {
		a, b := points[i - 1], points[i]
		append(
			&ctx.quads,
			gpu.UI_Quad {
				rect = {a.x, top, b.x - a.x, height},
				uv = {
					0,
					1,
					(a.y - top) / height,
					(b.y - top) / height,
				},
				color = gpu.pack_hex(rgb, 64),
				border_color = gpu.pack_hex(rgb, 0),
				flags = gpu.QUAD_FLAG_GRADIENT,
				clip_index = clip,
			},
		)
	}
	for i in 1 ..< n {
		a, b := points[i - 1], points[i]
		ui.stroke(&ctx, a.x, a.y, b.x, b.y, rgb, width)
	}
}

main :: proc() {
	if !run() do os.exit(1)
}

run :: proc() -> bool {
	host = context
	poses[0].axis = {1, 0}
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
	scale: f32
	tiles := make([]u8, 8 * 64 * 64 * 4, context.temp_allocator)
	scene := open_scene(&scale, raw_data(tiles))
	defer close_scene(scene)
	for i in 0 ..< 8 {
		for y in 0 ..< 64 {
			for x in 0 ..< 64 {
				dx, dy := f32(x) - 31.5, f32(y) - 31.5
				tiles[4 * ((i * 64 + y) * 64 + x) + 3] = u8(
					255 *
					clamp(
						32.5 - math.sqrt(dx * dx + dy * dy),
						0,
						1,
					),
				)
			}
		}
	}
	win: platform.Window
	if err := platform.open_window(
		&win,
		"Gauntlet",
		"skjar-gauntlet",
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
	r: gpu.Renderer
	if !ui.configure_renderer(&r, &win, bake(root, scale, platform.pixel_scale(&win))) do return false
	defer gpu.destroy_renderer(&r)
	if !gpu.queue_picture(&r, tiles, 0, 0, 64, 8 * 64) do return false
	fmt.println(
		gpu.renderer_device_name(&r),
		gpu.presentation_name(&r),
		win.width,
		win.height,
		win.scale,
	)
	input: headless.Input
	for !win.should_close {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		if win.resized && !ui.configure_renderer(&r, &win, nil) do return false
		if win.needs_redraw && win.timing.callback == 0 {
			win.needs_redraw = false
			ui.begin_frame(&ctx, &win, &input, &r)
			k := int(
				draw_scene(
					scene,
					ctx.width,
					ctx.height,
					ctx.density.x,
				),
			)
			quads, clips := ui.end_frame(&ctx, &r)
			if k == 1 || k == freeze do fmt.println("geometry", k, len(quads), len(clips))
			if updates do fmt.println("PERF update", k)
			headless.reset_input(&input)
			switch gpu.draw_frame(&r, quads, clips) {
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
