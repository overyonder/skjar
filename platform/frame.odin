// A program can draw its own bar in place of the system's title bar. It says
// each frame where that bar is, and the system asks about it between frames.
package platform

import "../headless"

Window_Button  :: enum u8 {
	Minimize,
	Maximize,
	Close,
}
Window_Buttons :: bit_set[Window_Button;u8]

Edge  :: enum u8 {
	Top,
	Bottom,
	Left,
	Right,
}
Edges :: bit_set[Edge;u8]

Frame_Part :: enum u8 {
	Content,
	Bar,
	Minimize,
	Maximize,
	Close,
}

Own_Frame :: struct {
	on:         bool,           // The program draws the bar
	maximized:  bool,
	covered:    bool,           // The desktop shows the window full screen
	offered:    Window_Buttons, // What this desktop can do, and the program should draw
	fixed:      Edges,          // Held in place by the desktop, or with no edge to pull
	inset:      f32,            // Room the system's own buttons take at the left of the bar
	bar:        f32,            // Height of the bar
	buttons:    [Window_Button]headless.Rect,
	controls:   [dynamic]headless.Rect, // In the bar, and not for moving the window
	edges:      Edges,          // Under the pointer, ready to be pulled
	press:      Frame_Press,
	held:       bool,
}

// A press on the bar moves the window once the pointer has travelled, so that a
// double click can still reach it.
@(private)
Frame_Press :: struct {
	x, y:   f32,
	ms:     u32,
	serial: u32,
}

@(private)
DOUBLE_CLICK_MS :: 500
@(private)
DRAG_DISTANCE :: 4
// How far from an edge it can be pulled, and how far along an edge counts as its corner.
@(private)
EDGE_INSIDE :: 5
@(private)
CORNER :: 16

// Whether the program should draw the window's buttons in this frame.
frame_visible :: proc(win: ^Window) -> bool {
	f := &win.frame
	return f.on && !win.fullscreen && !f.covered
}

// Tell the system where the bar is in the frame just drawn, in logical units.
set_bar :: proc(win: ^Window, height: f32, buttons: [Window_Button]headless.Rect, controls: []headless.Rect) {
	f := &win.frame
	f.bar, f.buttons = height, buttons
	clear(&f.controls)
	append(&f.controls, ..controls)
}

minimize :: proc(win: ^Window) {
	_minimize(win)
}

set_maximized :: proc(win: ^Window, on: bool) {
	if win.frame.maximized != on do _set_maximized(win, on)
}

// Ask for the window to close, as the system's own button does.
request_close :: proc(win: ^Window) {
	close_request(win)
}

// The pointer to show: an edge's own, or the program's.
@(private)
shown_cursor :: proc(win: ^Window) -> headless.Cursor {
	return win.frame.edges != {} ? edge_cursor(win.frame.edges) : win.cursor
}

@(private)
frame_part :: proc(win: ^Window, x, y: f32) -> Frame_Part {
	inside :: #force_inline proc(r: headless.Rect, x, y: f32) -> bool {
		return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
	}
	f := &win.frame
	if !frame_visible(win) do return .Content
	for r, button in f.buttons {
		if button in f.offered && inside(r, x, y) do return Frame_Part(int(Frame_Part.Minimize) + int(button))
	}
	if y < 0 || y >= f.bar || x < 0 || x >= f32(win.width) do return .Content
	for r in f.controls do if inside(r, x, y) do return .Content
	return .Bar
}

// The edges to pull from a point, which can lie outside the window.
@(private)
frame_edges :: proc(win: ^Window, x, y, reach: f32) -> (edges: Edges) {
	f := &win.frame
	w, h := f32(win.width), f32(win.height)
	if !frame_visible(win) || f.maximized || win.fixed_size != {} do return
	if x >= reach && y >= reach && x < w - reach && y < h - reach do return
	if y < reach do edges += {.Top}
	if y >= h - reach do edges += {.Bottom}
	if x < reach do edges += {.Left}
	if x >= w - reach do edges += {.Right}
	// Close to a corner, both of its edges move.
	if edges & {.Top, .Bottom} != {} {
		if x < CORNER do edges += {.Left}
		if x >= w - CORNER do edges += {.Right}
	}
	if edges & {.Left, .Right} != {} {
		if y < CORNER do edges += {.Top}
		if y >= h - CORNER do edges += {.Bottom}
	}
	return edges - f.fixed
}

@(private)
edge_cursor :: proc(edges: Edges) -> headless.Cursor {
	switch edges {
	case {.Top}, {.Bottom}:
		return .Resize_NS
	case {.Left}, {.Right}:
		return .Resize_EW
	case {.Top, .Left}, {.Bottom, .Right}:
		return .Resize_NWSE
	case {.Top, .Right}, {.Bottom, .Left}:
		return .Resize_NESW
	}
	return .Default
}

// A press on the bar. True for the second of a double click.
@(private)
press_bar :: proc(win: ^Window, x, y: f32, ms, serial: u32) -> (double: bool) {
	f := &win.frame
	last := f.press
	double = last.ms != 0 && ms - last.ms <= DOUBLE_CLICK_MS && abs(x - last.x) <= DRAG_DISTANCE && abs(y - last.y) <= DRAG_DISTANCE
	f.press = {x, y, double ? 0 : ms, serial}
	f.held = !double
	return
}

// Whether a held press has travelled far enough to move the window.
@(private)
drags_bar :: proc(win: ^Window, x, y: f32) -> bool {
	f := &win.frame
	if !f.held || abs(x - f.press.x) <= DRAG_DISTANCE && abs(y - f.press.y) <= DRAG_DISTANCE do return false
	f.held, f.press = false, {}
	return true
}
