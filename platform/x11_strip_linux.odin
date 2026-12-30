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
	if !s.asked {
		s.asked = true
		if !open_x11_display(d) do return
		if !x11_atoms(d, {"_NET_CLIENT_LIST", "_NET_WM_NAME"}, s.atoms[:]) do close_x11_display(d)
	}
	if !d.open do return

	over: u32
	defer s.over = over
	list, listed := get_property(d, d.root, s.atoms[0], 4096)
	if !listed do return
	windows := property_words(list)
	first: u32
	for id in windows {
		name := get_property(d, id, s.atoms[1], 256) or_continue
		if string(name.bytes) == title do first = id
	}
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
		if 2 * across > strip.w && 2 * down > strip.h do over = id
	}
	if over == 0 || over != s.over do return
	UNMAP_WINDOW :: 10
	x11_send(d, UNMAP_WINDOW, 0, over)
	flush_x11(d)
}

close_side_strip :: proc(s: ^Side_Strip) {
	close_x11_display(&s.wire)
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
