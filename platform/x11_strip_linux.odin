package platform

import "base:runtime"
import "core:time"

/*
Some programs keep their buttons in a narrow window beside the main one. A
desktop that tiles its windows chooses their places itself, and usually puts
the narrow one in the middle of the other, over what the user is looking at.

Wayland programs can tie the two together, so this only looks at X11 windows.
*/
Side_Strip :: struct {
	wire:   X11,
	asked:  bool,
	looked: time.Tick,
	atoms:  [2]u32,
	over:   u32, // The strip that covered the main window at the last look
}

@(private = "file")
X11_Area :: struct {
	x, y, w, h: i32,
}

// Call this as often as you like. It looks once a second, and takes a strip off
// the screen when it has covered the window with this title twice in a row.
// One that's still on its way to its own place is left alone.
clear_side_strip :: proc(s: ^Side_Strip, title: string) {
	if s.looked != {} && time.tick_since(s.looked) < time.Second do return
	s.looked = time.tick_now()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	d := &s.wire
	over: u32
	defer s.over = over
	windows, first := titled_window(s, title)
	if first == 0 do return
	area, placed := x11_area(d, first)
	if !placed do return
	for id in windows {
		WM_TRANSIENT_FOR :: 68
		owner := get_property(d, id, WM_TRANSIENT_FOR, 4) or_continue
		if words := property_words(owner); len(words) != 1 || words[0] != first do continue
		strip := x11_area(d, id) or_continue
		if strip.h < 3 * strip.w do continue // A message or a dialogue
		across := min(strip.x + strip.w, area.x + area.w) - max(strip.x, area.x)
		down := min(strip.y + strip.h, area.y + area.h) - max(strip.y, area.y)
		// Centred on the edge between two windows, it covers half its own width of each.
		if 4 * across > strip.w && 2 * down > strip.h do over = id
	}
	if over == 0 || over != s.over do return
	UNMAP_WINDOW :: 10
	x11_send(d, UNMAP_WINDOW, 0, over)
	flush_x11(d)
}

// Some programs draw at the size they asked for, and miss the one a tiling desktop
// gave them if it came before they had anything to draw. Send it again. Nobody acts
// on the size they already have, so a slightly narrower one goes first.
// A window that still has the shape of `w` by `h` got what it asked for.
repeat_size :: proc(s: ^Side_Strip, title: string, w, h: i32) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	_, window := titled_window(s, title)
	if window == 0 do return
	area, placed := x11_area(&s.wire, window)
	if !placed || area.w < 2 || abs(area.w * h - area.h * w) < 4 * max(w, h) do return
	for width in ([?]i32{area.w - 1, area.w}) {
		e := X11_Event{configure = {event = window, window = window, x = i16(area.x), y = i16(area.y), width = u16(width), height = u16(area.h)}}
		e.kind = .Configure
		send_event(&s.wire, window, 0, &e)
	}
	flush_x11(&s.wire)
}

close_side_strip :: proc(s: ^Side_Strip) {
	close_x11_display(&s.wire)
}

// Every window on the desktop, and the one with this title
@(private = "file")
titled_window :: proc(s: ^Side_Strip, title: string) -> (windows: []u32, found: u32) {
	d := &s.wire
	if !s.asked {
		s.asked = true
		if !open_x11_display(d) do return
		if !x11_atoms(d, {"_NET_CLIENT_LIST", "_NET_WM_NAME"}, s.atoms[:]) do close_x11_display(d)
	}
	if !d.open do return
	list, _ := get_property(d, d.root, s.atoms[0], 4096)
	windows = property_words(list)
	for id in windows {
		name := get_property(d, id, s.atoms[1], 256) or_continue
		if string(name.bytes) == title do found = id
	}
	return
}

// Where a window is on the screen, without its frame
@(private = "file")
x11_area :: proc(d: ^X11, window: u32) -> (a: X11_Area, ok: bool) {
	GET_GEOMETRY, TRANSLATE_COORDINATES :: 14, 40
	x11_send(d, GET_GEOMETRY, 0, window)
	size := x11_answer(d) or_return
	size.at += 8
	a.w, a.h = i32(x11_u16(&size)), i32(x11_u16(&size))
	x11_send(d, TRANSLATE_COORDINATES, 0, window, d.root, 0)
	place := x11_answer(d) or_return
	place.at += 4
	a.x, a.y = i32(i16(x11_u16(&place))), i32(i16(x11_u16(&place)))
	return a, true
}
