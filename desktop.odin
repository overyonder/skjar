package skjar

import "base:runtime"
import "core:time"
import "gpu"
import "headless"
import "platform"

// Keep the desktop at a stable address. All native calls are made by
// its owning thread. A worker may only use wake after publishing a result.
Desktop :: struct {
	quit:       bool,
	id:         cstring,
	dispatcher: platform.Dispatcher,
	batch:      [dynamic]^Window,
	log:        ^Event_Log,
	retired:    ^Window,
	failed:     bool,
	allocator:  runtime.Allocator, // The one that was in use at open
}

// The frame, input and renderer belong to this window, not to the last
// window that happened to dispatch an event on the thread.
Window :: struct {
	desktop:     ^Desktop,
	native:      platform.Window,
	renderer:    gpu.Renderer,
	canvas:      Context,
	input:       Input,
	face:        Mono_Font,
	deadline:    time.Tick,
	next:        ^Window,
	drawing:     bool,
	pending_gpu: bool,
	pad:         ^Native_Controller,
	picker:      ^File_Request,
}

open :: proc(
	d: ^Desktop,
	id: cstring,
	events := false,
) -> bool {
	if id == nil || d.id != nil do return false
	if !platform.open_dispatcher(&d.dispatcher) do return false
	d.id = id
	d.allocator = context.allocator
	if events do d.log = create_log()
	return true
}

window :: proc(
	d: ^Desktop,
	options: Options,
) -> (
	result: ^Window,
	ok: bool,
) {
	if d.id == nil || d.failed do return nil, false
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	context.allocator = d.allocator
	w := new(Window)
	w.desktop = d
	defer if !ok do free(w)
	id := options.id if options.id != nil else d.id
	title := options.title if options.title != nil else id
	size := options.size
	if size == {} do size = {800, 600}
	if !open_native(&w.native, title, id, size.x, size.y, options.own_frame) do return nil, false
	defer if !ok do platform.close_window(&w.native)
	w.native.owner = w
	platform.bind_input(&w.native, &w.input)
	if options.fixed_size do platform.fix_size(&w.native)
	w.face = build_mono_font()
	defer if !ok do destroy_mono_font(&w.face)
	init_context(&w.canvas, &w.face)
	defer if !ok do destroy_context(&w.canvas)
	w.canvas.window = w
	if !configure_mono(&w.canvas, &w.native, &w.renderer) do return nil, false
	if options.controller != .Disabled {
		w.pad = new(Native_Controller)
		w.pad.state.mode = options.controller
		w.native.redraw_on_wake = true
	}
	if d.log != nil do platform.listen(&w.native, record_event)
	platform.attach(&d.dispatcher, &w.native)
	reserve(&d.batch, len(d.dispatcher.windows))
	d.quit = false
	return w, true
}

close :: proc {
	close_desktop,
	close_native_window,
}

@(private)
release_closed :: proc(d: ^Desktop) {
	for d.retired != nil {
		w := d.retired
		d.retired = w.next
		free(w, d.allocator)
	}
}

@(private)
close_native_window :: proc(w: ^Window) {
	if w == nil || w.desktop == nil do return
	d := w.desktop
	context.allocator = d.allocator
	if w.picker != nil do cancel(w.picker)
	platform.detach(&d.dispatcher, &w.native)
	w.native.listener = nil
	if w.pad != nil {
		disconnect_pad(w)
		free(w.pad)
		w.pad = nil
	}
	d.failed |= w.renderer.validation_errs != 0
	gpu.destroy_renderer(&w.renderer)
	destroy_context(&w.canvas)
	destroy_mono_font(&w.face)
	platform.close_window(&w.native)
	if len(d.dispatcher.windows) == 0 do d.quit = true
	// Event and ready slices already returned to the caller remain
	// stable until wait. Only the small handle survives this close.
	w.desktop = nil
	w.next = d.retired
	d.retired = w
	if d.log != nil do discard_pending(d.log, w)
}

@(private)
close_desktop :: proc(d: ^Desktop) {
	if d.id == nil do return
	context.allocator = d.allocator
	for len(d.dispatcher.windows) > 0 {
		close_native_window(
			(^Window)(
				d.dispatcher.windows[len(d.dispatcher.windows) - 1].owner,
			),
		)
	}
	release_closed(d)
	platform.close_dispatcher(&d.dispatcher)
	if d.log != nil do destroy_log(d.log)
	delete(d.batch)
	d^ = {}
}

wake :: proc(d: ^Desktop) {
	platform.wake_dispatcher(&d.dispatcher)
}

redraw :: proc(w: ^Window) {
	w.native.needs_redraw = true
}

// Multiple requests for the same window coalesce at the earliest time.
redraw_after :: proc(w: ^Window, delay: time.Duration) {
	if delay <= 0 {
		redraw(w)
		return
	}
	next := time.tick_add(time.tick_now(), delay)
	if w.deadline == {} || time.tick_diff(next, w.deadline) > 0 do w.deadline = next
}

@(private)
drawable :: #force_inline proc(win: ^platform.Window) -> bool {
	return(
		!win.hidden &&
		!win.native.minimized &&
		win.timing.callback == 0 &&
		platform.configured(win) \
	)
}

@(private)
timeout_ms :: proc(d: ^Desktop) -> i32 {
	if d.log != nil && pending_events(d.log) do return 0
	deadline: time.Tick
	retry := false
	for n in d.dispatcher.windows {
		if n.should_close do return 0
		if !drawable(n) do continue
		w := (^Window)(n.owner)
		if n.resized do return 0
		// A zero swapchain extent needs a new configure, never a timer.
		if !w.renderer.ring_ready do continue
		if n.needs_redraw && !w.pending_gpu do return 0
		if w.pending_gpu {
			retry = true
			continue
		}
		if w.deadline != {} && (deadline == {} || time.tick_diff(w.deadline, deadline) > 0) do deadline = w.deadline
	}
	if retry do return 1
	if deadline == {} do return -1
	left := time.tick_diff(time.tick_now(), deadline)
	if left <= 0 do return 0
	return i32(
		min(
			1 + (left - 1) / time.Millisecond,
			time.Duration(max(i32)),
		),
	)
}

// Dispatch at least once even on an animating desktop. All windows
// retain their input until they draw, independent of each other's pace.
wait :: proc(d: ^Desktop) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	context.allocator = d.allocator
	clear(&d.batch)
	release_closed(d)
	if d.quit || d.failed do return !d.failed
	if !platform.dispatch(&d.dispatcher, timeout_ms(d)) do return false
	if d.log != nil do publish_events(d.log)
	i := 0
	for i < len(d.dispatcher.windows) {
		n := d.dispatcher.windows[i]
		w := (^Window)(n.owner)
		if n.should_close {
			close(w)
			continue
		}
		i += 1
		if w.pad != nil && !n.focused do disconnect_pad(w)
		if !drawable(n) do continue
		if w.deadline != {} &&
		   time.tick_since(w.deadline) >= 0 {
			n.needs_redraw = true
			w.deadline = {}
		}
		if headless.update_zoom(&w.canvas.frame, &w.input) ||
		   n.resized {
			if !configure_mono(&w.canvas, n, &w.renderer) do return false
		}
		w.pending_gpu = false
		if !n.needs_redraw || !w.renderer.ring_ready do continue
		if len(d.dispatcher.windows) > 1 {
			available, ok := gpu.try_frame(&w.renderer)
			if !ok do return false
			if !available {
				w.pending_gpu = true
				continue
			}
		}
		append(&d.batch, w)
	}
	return !d.failed
}

ready :: proc(d: ^Desktop) -> []^Window {
	// A close request can be accepted while handling this batch's events.
	count := 0
	for w in d.batch {
		if w.desktop != nil &&
		   !w.drawing &&
		   w.renderer.ring_ready &&
		   drawable(&w.native) &&
		   w.native.needs_redraw {
			d.batch[count] = w
			count += 1
		}
	}
	resize(&d.batch, count)
	return d.batch[:]
}

begin :: proc(w: ^Window) -> (^Frame, bool) {
	if w == nil || w.desktop == nil || w.drawing || !w.renderer.ring_ready || !drawable(&w.native) do return nil, false
	w.native.needs_redraw = false
	w.drawing = true
	begin_frame(&w.canvas, &w.native, &w.input, &w.renderer)
	if w.pad != nil do sample_pad(w)
	return &w.canvas, true
}

present :: proc(f: ^Frame) -> bool {
	if f == nil || f.window == nil || !f.window.drawing do return false
	w := f.window
	w.drawing = false
	if w.pad != nil do finish_controller(f)
	quads, clips := end_frame(f, &w.renderer)
	// Submission itself can dispatch more input. Preserve that input
	// for the *next* draw, including when recreation is requested.
	headless.reset_input(&w.input)
	// A handler can hide its own window in the middle of a draw.
	if w.native.hidden || !platform.configured(&w.native) do return true
	switch gpu.draw_frame(&w.renderer, quads, clips) {
	case .Presented:
		w.native.needs_redraw |= f.animating || f.theme.dirty
	case .Minimized:
	case .Recreated:
		redraw(w)
	case .Error:
		return false
	}
	return w.renderer.validation_errs == 0
}

show :: proc(w: ^Window) {
	platform.set_visible(&w.native, true)
}

hide :: proc(w: ^Window) {
	if w.pad != nil do disconnect_pad(w)
	platform.set_visible(&w.native, false)
}

set_title :: proc(w: ^Window, title: string) {
	platform.set_title(&w.native, title)
}

fullscreen :: proc(w: ^Window, on: bool) {
	platform.set_fullscreen(&w.native, on)
}

@(private)
Native_Controller :: struct {
	state:   Controller,
	devices: platform.Gamepads,
	reading: bool,
}

@(private)
disconnect_pad :: proc(w: ^Window) {
	p := w.pad
	if !p.reading do return
	platform.close_gamepads(&p.devices)
	p.reading = false
	if w.drawing do return
	p.state = Controller {
		mode  = p.state.mode,
		focus = p.state.focus,
	}
}

@(private)
sample_pad :: proc(w: ^Window) {
	p := w.pad
	sample: Pad
	if w.native.focused {
		p.reading = true
		when ODIN_OS == .Windows do p.devices.raw_enabled = true
		sample = platform.read_gamepads(
			&p.devices,
			&w.native,
			true,
		)
	}
	controller_input(&w.canvas, &p.state, sample, p.state.mode)
}
