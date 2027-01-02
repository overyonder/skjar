// Logical coordinates and input are shared. Each backend owns its event
// loop, native window, and presentation protocol.
package platform

import "../headless"
import "base:runtime"
import "core:strings"

// Vulkan loader dynamic library name for the target OS, then a software
// driver to open directly when the loader offers no usable device.
when ODIN_OS != .Darwin {
	VULKAN_LOADER_LIB   :: _VULKAN_LOADER_LIB
	VULKAN_SOFTWARE_LIB :: _VULKAN_SOFTWARE_LIB
}

when ODIN_OS == .Linux {
	// Where the program ships SwiftShader, seen from its own folder. Change it
	// before the renderer starts to keep the file somewhere else in there.
	software_driver := string(VULKAN_SOFTWARE_LIB)
}

// Native pickers return a path. The caller opens or creates the file.
Chooser_Mode :: enum {
	Open_File,
	Open_Folder,
	Save_File,
}

// Failure reason returned by open_window.
Window_Error :: enum u8 {
	None,              // window opened and configured cleanly
	No_Display_Server, // no display specified or available
	Connect_Failed,    // display server connection failed
	Missing_Protocol,  // required compositor global missing
	Surface_Failed,    // window surface or shell setup failed
	Configure_Failed,  // initial configure handshake failed
}

/*
Returns a human-readable message for a `Window_Error`.

*Does not allocate*
*/
window_error_string :: proc(err: Window_Error) -> string {
	switch err {
	case .None:
		return "ok"
	case .No_Display_Server:
		return "no Wayland or X11 display found"
	case .Connect_Failed:
		return "failed to connect to display server"
	case .Missing_Protocol:
		return(
			"compositor missing Wayland or linux-dmabuf globals" \
		)
	case .Surface_Failed:
		return "failed to create window surface"
	case .Configure_Failed:
		return "initial window configure handshake failed"
	}
	return "unknown platform error"
}

PROFILE_UI :: #config(PROFILE_UI, false)

// A frame callback grants the next redraw. Presentation
// feedback tells us when this particular commit was shown.
Presentation :: struct {
	manager:     u32,
	callback:    u32,
	pending:     [8]u32,
	clock_id:    u32,
	clock_known: bool,
	input_ns:    u64,
	inputs:      [8]u64,
	submitted:   []u64,
	timestamps:  []u64,
	sent:        int,
	received:    int,
	discarded:   int,
}

/*
OS-agnostic window state owning private native protocol state.
*/
Window :: struct {
	app_id:             cstring,       // Borrowed until close_window
	focused:            bool,
	appearance:         Appearance,
	reader:             ^headless.Reader,
	timing:             Presentation,  // Wayland feedback in frame measurements
	native:             Native_Window, // OS-specific private state
	input:              ^headless.Input,
	input_storage:      headless.Input_Buffer,
	touch:              Contact,
	paste:              [dynamic]u8,
	listener:           Listener,
	owner:              rawptr,
	caption:            cstring,
	fixed_size:         [2]u32,
	hidden, fullscreen: bool,
	frame:              Own_Frame, // The bar and the edges, when the program draws its own
	redraw_on_wake:     bool,
	cursor:             headless.Cursor,
	width:              u32,
	height:             u32,
	scale:              u32,  // pixels per SCALE_UNIT logical units
	resized:            bool,
	needs_redraw:       bool,
	should_close:       bool,
}

// Signal after publishing work. The owner joins all producers before
// closing its window. Multiple completions share a single wakeup.
wake_window :: proc(win: ^Window) {
	_wake_window(win)
}

// Do a job on the thread that opened the window, and wait for its answer.
// Windows takes back what a thread holds of a window when that thread ends.
// The owner keeps answering messages until the thread that asked is done.
run_on_window :: proc(win: ^Window, data: ^$T, job: proc(data: ^T) -> bool) -> bool {
	when ODIN_OS == .Windows {
		return _run_on_window(win, data, cast(proc(data: rawptr) -> bool)job)
	} else {
		return job(data)
	}
}

// Show and hide a notice on the thread that opened the window. It sits this far
// above the bottom of the screen, in logical units.
@(private)
NOTICE_MARGIN :: 56

// Represent scale in 120ths. Round the extent once,
// halfway up, and keep layout and pointer coordinates logical.
SCALE_UNIT :: 120

// Physical dimensions of the display containing the window.
output_size :: proc(
	win: ^Window = nil,
) -> (
	width, height: int,
) {
	return _output_size(win)
}

pixel_scale :: proc(win: ^Window) -> f32 {
	return f32(win.scale) / SCALE_UNIT
}

buffer_size :: proc(win: ^Window) -> (width, height: u32) {
	if win.native.pixels != {} do return win.native.pixels[0], win.native.pixels[1]
	pixels :: proc(size, scale: u32) -> u32 {
		n := u64(size) * u64(scale) + SCALE_UNIT / 2
		return max(1, u32(n / SCALE_UNIT))
	}
	return pixels(
		win.width,
		win.scale,
	), pixels(win.height, win.scale)
}

// The three rows of letters, from the first key of the upper one
@(private, rodata)
english := "qwertyuiop    asdfghjkl     zxcvbnm"

// Where the user has each letter from a to z, for a program that takes keys by
// their place. These are a PC's numbers for them: Q is 16 on an English keyboard
// and 30 on a French one. A layout without all the letters goes by the English
// keyboard. They're all 0 when nothing has said what the layout is.
letter_keys :: proc(win: ^Window = nil) -> (places: [26]u8) {
	FIRST :: 16
	for &place, i in places {
		known: bool
		place, known = _letter_key(win, 'a' + rune(i))
		if !known do return {}
		if place != 0 do continue
		for letter, at in english do if letter != ' ' do places[int(letter - 'a')] = u8(FIRST + at)
		return
	}
	return
}

/*
Opens a native toplevel window and determines its initial size.
Keep app_id alive until close_window. With own_frame the program draws the
bar and its buttons, as frame.odin explains.
*/
open_window :: proc(
	win: ^Window,
	title: cstring,
	app_id: cstring,
	width: u32,
	height: u32,
	own_frame := false,
) -> Window_Error {
	err := _open_window(win, title, app_id, width, height, own_frame)
	if err == .None {
		win.app_id = app_id
		win.paste.allocator = runtime.heap_allocator()
		win.input_storage.clipboard = {
			win,
			read_clipboard,
			write_clipboard,
		}
		win.caption = strings.clone_to_cstring(string(title))
	}
	return err
}

/*
Releases the native window resources. Must run after `gpu.destroy_renderer`.
*/
close_window :: proc(win: ^Window) {
	headless.destroy_input_buffer(&win.input_storage)
	delete(win.paste)
	delete(win.frame.controls)
	win.frame = {}
	win.listener, win.input = nil, nil
	_close_window(win)
	headless.destroy_reader(win.reader)
	win.reader = nil
	delete(win.caption)
	win.caption = nil
}

/*
Drains pending OS events without blocking, writing pointer and
keyboard activity into `input` if non-nil. Returns `false` if
the display connection errored or closed.
*/
poll_events :: proc(
	win: ^Window,
	input: ^headless.Input = nil,
) -> bool {
	previous := win.input
	if input != nil do bind_input(win, input)
	defer win.input = previous
	return _poll_events(win)
}

/*
Blocks until at least one OS event arrives or `timeout_ms`
elapses (`-1` waits indefinitely), writing pointer and keyboard
activity into `input` if non-nil. Returns `false` if the
display connection errored or closed.
*/
wait_events :: proc(
	win: ^Window,
	input: ^headless.Input = nil,
	timeout_ms: i32 = -1,
) -> bool {
	previous := win.input
	if input != nil do bind_input(win, input)
	defer win.input = previous
	return _wait_events(win, timeout_ms)
}

configured :: #force_inline proc(win: ^Window) -> bool {
	when ODIN_OS == .Linux do return win.native.x11.open || win.native.configured
	else do return true
}

// X11 shows a window as soon as it's told to, even an empty one. So the renderer
// says when it has the first picture. Wayland waits for that by itself.
show_first_picture :: #force_inline proc(win: ^Window) {
	when ODIN_OS == .Linux do show_x11_window(win)
}

set_title :: proc(win: ^Window, title: string) {
	if title == string(win.caption) do return
	previous := win.caption
	win.caption = strings.clone_to_cstring(title)
	delete(previous)
	_set_title(win)
}

set_fullscreen :: proc(win: ^Window, on: bool) {
	if win.fullscreen == on do return
	win.fullscreen = on
	_set_fullscreen(win)
	win.needs_redraw = true
}

fix_size :: proc(win: ^Window) {
	win.fixed_size = {win.width, win.height}
	_fix_size(win)
}

set_visible :: proc(win: ^Window, visible: bool) {
	if win.hidden != visible do return
	win.hidden = !visible
	_set_visible(win)
	if visible do win.needs_redraw = true
}

set_cursor :: #force_inline proc(
	win: ^Window,
	cursor: headless.Cursor,
) {
	if win.cursor == cursor do return
	win.cursor = cursor
	_set_cursor(win)
}
