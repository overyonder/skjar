package skjar

import "base:runtime"
import "core:fmt"
import "gpu"
import "headless"
import "platform"

type_scale :: proc(
	ctx: ^Context,
	win: ^platform.Window,
) -> f32 {
	return platform.pixel_scale(win) * ctx.zoom.scale
}

// Refresh the atlas only when the pixel density changes.
configure_mono :: proc(
	ctx: ^Context,
	win: ^platform.Window,
	r: ^gpu.Renderer,
) -> bool {
	scale := type_scale(ctx, win)
	pixels: [dynamic]u8
	if scale != ctx.font.scale {
		pixels = bake_mono(ctx.font, scale)
	}
	return configure_renderer(r, win, pixels)
}

@(private = "file")
open_native :: proc(
	win: ^platform.Window,
	title, app_id: cstring,
	width, height: u32,
) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	err := platform.open_window(
		win,
		title,
		app_id,
		width,
		height,
	)
	if err != .None do fmt.eprintln(platform.window_error_string(err))
	return err == .None
}

@(private = "file")
escape_pressed :: proc(input: ^headless.Input) -> bool {
	for key in headless.input_keys(input) {
		if key == .Escape do return true
	}
	return false
}

/*
Run a native window until it closes or Escape is pressed.
Disable close_on_escape when controls handle Escape themselves.
Returns false on a window, rendering or validation error.

Draw receives the same state pointer on each frame. Set
ctx.animating to request another frame. Otherwise the loop
sleeps until an event arrives. Temporary allocations made
in draw expire when the frame ends.
*/
run_native :: proc(
	title, app_id: cstring,
	width, height: u32,
	state: ^$T,
	draw: proc(ctx: ^Context, state: ^T),
	close_on_escape := true,
) -> bool {
	win: platform.Window
	if !open_native(&win, title, app_id, width, height) do return false
	defer platform.close_window(&win)

	font := build_mono_font()
	defer destroy_mono_font(&font)
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)
	r: gpu.Renderer
	if !configure_mono(&ctx, &win, &r) do return false
	defer gpu.destroy_renderer(&r)

	input: headless.Input
	for !win.should_close &&
	    (!close_on_escape || !escape_pressed(&input)) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		if headless.update_zoom(&ctx.frame, &input) ||
		   win.resized {
			if !configure_mono(&ctx, &win, &r) do return false
		}
		if win.needs_redraw && win.timing.callback == 0 {
			win.needs_redraw = false
			begin_frame(&ctx, &win, &input, &r)
			draw(&ctx, state)
			quads, clips := end_frame(&ctx, &r)
			result := gpu.draw_frame(&r, quads, clips)
			headless.reset_input(&input)
			switch result {
			case .Presented:
				win.needs_redraw |=
					ctx.animating || ctx.theme.dirty
			case .Recreated:
				continue
			case .Minimized:
			case .Error:
				return false
			}
		}
		if win.should_close do break
		if !platform.wait_events(&win, &input) do return false
	}
	return r.validation_errs == 0
}

Options :: struct {
	title, id: cstring,
	size:      [2]u32,
}

run :: proc {
	run_native,
	run_app,
}

@(private)
run_app :: proc(
	options: Options,
	state: ^$T,
	draw: proc(f: ^Frame, state: ^T),
) -> bool {
	return run_native(
		options.title,
		options.id,
		options.size.x,
		options.size.y,
		state,
		draw,
		false,
	)
}
