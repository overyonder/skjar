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
		context.allocator = context.temp_allocator
		pixels = bake_mono(ctx.font, scale)
	}
	return configure_renderer(r, win, pixels)
}

@(private)
open_native :: proc(
	win: ^platform.Window,
	title, app_id: cstring,
	width, height: u32,
	own_frame := false,
) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	err := platform.open_window(
		win,
		title,
		app_id,
		width,
		height,
		own_frame,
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

What the window keeps comes from context.allocator, which can be an arena.
Once it's open, a frame like the last one allocates nothing.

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
	return run_loop(
		{title = title, id = app_id, size = {width, height}},
		state,
		draw,
		close_on_escape,
	)
}

Options :: struct {
	title, id:  cstring,
	size:       [2]u32,
	fixed_size: bool,
	own_frame:  bool, // The program draws the bar, as bar.odin explains
	controller: Controller_Mode,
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
	return run_loop(options, state, draw, false)
}

@(private)
run_loop :: proc(
	options: Options,
	state: ^$T,
	draw: proc(f: ^Frame, state: ^T),
	close_on_escape: bool,
) -> bool {
	desktop: Desktop
	id := options.id if options.id != nil else options.title
	if !open(&desktop, id) do return false
	defer close(&desktop)
	_, created := window(&desktop, options)
	if !created do return false
	for !desktop.quit {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		if !wait(&desktop) do return false
		for w in ready(&desktop) {
			if close_on_escape && escape_pressed(&w.input) do return w.renderer.validation_errs == 0
			f, ok := begin(w)
			if !ok do return false
			draw(f, state)
			if !present(f) do return false
		}
	}
	return !desktop.failed
}
