#+build linux
#+private
package platform

import "../headless"

import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "keys"

X11_Window :: struct {
	using wire:           X11,
	window:               u32,
	protocols, delete_wm: u32,
	resources:            u32,
	randr, shape, render: u8, // What their requests start with, or 0
	keyboard:             u8,
	randr_event:          u8,
	keyboard_event:       u8,
	output:               u32,
	can_show_marquee:     bool,
	marquee:              X11_Marquee,
	transfer:             X11_Transfer,
	cursors:              [headless.Cursor]u32,
	cursor_font:          u32,
	frame:                X11_Frame,
	maximize:             bool, // Asked for before the window is shown
	shared:               []u8, // Ordinary memory when X11 draws without libxcb
	exposed:              bool,
	input_method:         X11_Input_Method,
}

X11_Mask :: enum {
	Key_Press             = 0,
	Key_Release           = 1,
	Button_Press          = 2,
	Button_Release        = 3,
	Enter                 = 4,
	Leave                 = 5,
	Pointer_Motion        = 6,
	Exposure              = 15,
	Structure_Notify      = 17,
	Substructure_Notify   = 19,
	Substructure_Redirect = 20,
	Focus_Change          = 21,
	Property_Change       = 22,
}

connect_x11 :: proc(win: ^Window) -> Window_Error {
	n := &win.native.x11
	if !open_x11_display(&n.wire) do return .Connect_Failed
	GET_VERSION, SELECT_INPUT :: 0, 4
	if op, event, ok := x11_extension(&n.wire, "RANDR"); ok {
		x11_send(&n.wire, op, GET_VERSION, 1, 5)
		if r, answered := x11_answer(&n.wire); answered {
			major, minor := bus_u32(&r), bus_u32(&r)
			if major > 1 || major == 1 && minor >= 5 {
				n.randr, n.randr_event = op, event
				// Screen, CRTC and output changes
				x11_send(&n.wire, op, SELECT_INPUT, n.root, 1 | 2 | 4)
			}
		}
	}
	x11_outputs(win)
	return .None
}

open_x11 :: proc(
	win: ^Window,
	title, app_id: cstring,
) -> Window_Error {
	n := &win.native.x11
	d := &n.wire
	names := [?]string{"WM_PROTOCOLS", "WM_DELETE_WINDOW", "RESOURCE_MANAGER", "_NET_WM_PID"}
	atoms: [len(names)]u32
	if !x11_atoms(d, names[:], atoms[:]) do return .Configure_Failed
	n.protocols, n.delete_wm, n.resources = atoms[0], atoms[1], atoms[2]
	select_x11_events(d, n.root, {.Property_Change})
	find_x11_drawing(n)
	win.scale = x11_scale(n)
	w, h := buffer_size(win)
	mw, mh := x11_output_size(win)
	if mw > 0 do w = min(w, u32(max(1, mw - 32)))
	if mh > 0 do h = min(h, u32(max(1, mh - 80)))
	n.window = create_x11_window(d, 0, 0, w, h, {})
	if !open_selection(n) do return .Configure_Failed
	change_property(d, n.window, XA_WM_NAME, XA_STRING, transmute([]u8)string(title))
	id := string(app_id)
	change_property(d, n.window, XA_WM_CLASS, XA_STRING, transmute([]u8)strings.concatenate({id, "\x00", id, "\x00"}, context.temp_allocator))
	change_property_words(d, n.window, atoms[3], XA_CARDINAL, u32(linux.getpid()))
	change_property_words(d, n.window, n.protocols, XA_ATOM, n.delete_wm)
	select_x11_events(
		d,
		n.window,
		{
			.Key_Press,
			.Key_Release,
			.Button_Press,
			.Button_Release,
			.Pointer_Motion,
			.Enter,
			.Leave,
			.Focus_Change,
			.Exposure,
			.Structure_Notify,
			.Property_Change,
		},
	)
	open_x11_keyboard(win)
	apply_x11_cursor(win)
	open_x11_frame(win)
	// The driver has a connection of its own, and can only see a window that the
	// server has already made. This answer means that it has.
	GET_GEOMETRY :: 14
	x11_send(d, GET_GEOMETRY, 0, n.window)
	r, ok := x11_answer(d)
	if !ok do return .Configure_Failed
	r.at += 8
	x11_configure(win, i32(x11_u16(&r)), i32(x11_u16(&r)))
	win.resized, win.needs_redraw = false, true
	return .None
}

select_x11_events :: proc(d: ^X11, window: u32, events: bit_set[X11_Mask;u32]) {
	CHANGE_ATTRIBUTES, EVENTS :: 2, 1 << 11
	x11_send(d, CHANGE_ATTRIBUTES, 0, window, EVENTS, transmute(u32)events)
}

map_x11_window :: proc(d: ^X11, window: u32) {
	MAP_WINDOW :: 8
	x11_send(d, MAP_WINDOW, 0, window)
}

show_x11_window :: proc(win: ^Window) {
	n := &win.native
	d := &n.x11.wire
	if !n.x11.open || n.mapped || win.hidden do return
	n.mapped = true
	// The window manager only answers requests about a window that it knows.
	names := [?]string{"_NET_WM_STATE", "_NET_WM_STATE_FULLSCREEN", "_NET_WM_STATE_MAXIMIZED_VERT", "_NET_WM_STATE_MAXIMIZED_HORZ"}
	if win.fullscreen || n.x11.maximize {
		atoms: [len(names)]u32
		x11_atoms(d, names[:], atoms[:])
		first, last := win.fullscreen ? 1 : 2, n.x11.maximize ? 4 : 2
		change_property_words(d, n.x11.window, atoms[0], XA_ATOM, ..atoms[first:last])
	}
	map_x11_window(d, n.x11.window)
	flush_x11(d)
}

// With a picture, the window goes above the others and around the window
// manager, and shows that. It takes no clicks either.
create_x11_window :: proc(d: ^X11, x, y: i32, w, h: u32, picture: u32) -> u32 {
	CREATE_WINDOW, INPUT_OUTPUT :: 1, 1
	BACK_PIXMAP, BACK_PIXEL, BORDER_PIXEL, OVERRIDE_REDIRECT :: 1 << 0, 1 << 1, 1 << 3, 1 << 9
	id := new_x11_id(d)
	same: u8 // As the screen's depth, and its visual
	if picture == 0 do x11_send(d, CREATE_WINDOW, same, id, d.root, two(x, y), two(w, h), two(i32(0), INPUT_OUTPUT), 0, BACK_PIXEL | BORDER_PIXEL, 0, 0)
	else do x11_send(d, CREATE_WINDOW, same, id, d.root, two(x, y), two(w, h), two(i32(0), INPUT_OUTPUT), 0, BACK_PIXMAP | OVERRIDE_REDIRECT, picture, 1)
	return id
}

@(private = "file")
x11_cursor_shape :: proc(cursor: headless.Cursor) -> u32 {
	// Where they are in the server's own font of cursors
	switch cursor {
	case .Default:      return 68
	case .Pointer:      return 60
	case .Text:         return 152
	case .Resize_EW:    return 108
	case .Resize_NS:    return 116
	case .Resize_NWSE:  return 14
	case .Resize_NESW:  return 12
	case .Move:         return 52
	case .Grab:         return 58
	case .Grabbing:     return 52
	case .Not_Allowed:  return 0
	}
	return 68
}

@(private)
apply_x11_cursor :: proc(win: ^Window) {
	n := &win.native.x11
	if !n.open || n.window == 0 do return
	shown := shown_cursor(win)
	if n.cursors[shown] == 0 {
		OPEN_FONT, CREATE_GLYPH_CURSOR :: 45, 94
		if n.cursor_font == 0 {
			n.cursor_font = new_x11_id(&n.wire)
			font := "cursor"
			x11_send_bytes(&n.wire, OPEN_FONT, 0, {n.cursor_font, u32(len(font))}, transmute([]u8)font)
		}
		// Each cursor's outline follows it in the font. Black on white
		n.cursors[shown] = new_x11_id(&n.wire)
		at := x11_cursor_shape(shown)
		x11_send(&n.wire, CREATE_GLYPH_CURSOR, 0, n.cursors[shown], n.cursor_font, n.cursor_font, two(at, at + 1), 0, 0xffff << 16, 0xffff_ffff)
	}
	CHANGE_ATTRIBUTES, CURSOR :: 2, 1 << 14
	x11_send(&n.wire, CHANGE_ATTRIBUTES, 0, n.window, CURSOR, n.cursors[shown])
	flush_x11(&n.wire)
}

// The server forgets all that was ours with the connection.
close_x11 :: proc(n: ^Native_Window) {
	delete(n.x11.input_method.waiting)
	close_x11_display(&n.x11.wire)
}

// Read the live resource property, since it can change.
x11_scale :: proc(n: ^X11_Window) -> u32 {
	p, ok := get_property(&n.wire, n.root, n.resources, 1 << 20)
	if !ok || p.format != 8 || p.left != 0 do return SCALE_UNIT
	text := string(p.bytes)
	for line in strings.split_lines_iterator(&text) {
		if !strings.has_prefix(line, "Xft.dpi:") do continue
		dpi, valid := strconv.parse_f64(strings.trim_space(line[len("Xft.dpi:"):]))
		if valid && dpi >= 48 && dpi <= 768 do return u32(dpi * SCALE_UNIT / 96 + 0.5)
	}
	return SCALE_UNIT
}

// RandR monitor names survive output reordering. On older servers the
// root screen still gives a usable single display for window sizing.
x11_outputs :: proc(win: ^Window) {
	n := &win.native.x11
	s := &win.native.scaling
	clear(&s.outputs)
	n.output = 0
	if n.randr == 0 do return
	GET_MONITORS, GET_ATOM_NAME :: 42, 17
	x11_send(&n.wire, n.randr, GET_MONITORS, n.root, 1)
	r, ok := x11_answer(&n.wire)
	if !ok do return
	r.at += 4
	count := bus_u32(&r)
	r.at = 32
	for _ in 0 ..< count {
		name, primary := bus_u32(&r), bus_byte(&r)
		r.at += 1
		parts := x11_u16(&r)
		out := Scale_Output {
			id     = name,
			x      = i32(i16(x11_u16(&r))),
			y      = i32(i16(x11_u16(&r))),
			width  = i32(x11_u16(&r)),
			height = i32(x11_u16(&r)),
		}
		r.at += 8 + 4 * int(parts)
		if r.bad do break
		if out.width <= 0 || out.height <= 0 do continue
		x11_send(&n.wire, GET_ATOM_NAME, 0, name)
		if a, known := x11_answer(&n.wire); known {
			size := int(x11_u16(&a))
			if 32 + size <= len(a.data) do out.length = copy(out.connector[:], a.data[32:][:size])
		}
		if primary != 0 || n.output == 0 do n.output = out.id
		append(&s.outputs, out)
	}
}

x11_output_size :: proc(win: ^Window) -> (int, int) {
	n := &win.native.x11
	for o in win.native.scaling.outputs {
		if o.id == n.output do return int(o.width), int(o.height)
	}
	return int(n.width), int(n.height)
}

x11_configure :: proc(win: ^Window, w, h: i32) {
	if w <= 0 || h <= 0 do return
	n := &win.native.x11
	size := [2]u32{u32(w), u32(h)}
	changed := win.native.pixels != size || win.resized
	win.native.pixels = size
	win.width = max(
		1,
		(size.x * SCALE_UNIT + win.scale / 2) / win.scale,
	)
	win.height = max(
		1,
		(size.y * SCALE_UNIT + win.scale / 2) / win.scale,
	)
	if changed do resized(win)
	outputs := win.native.scaling.outputs[:]
	if len(outputs) <= 1 && win.reader == nil {
		if len(outputs) == 1 do outputs[0].inside = true
		return
	}
	// ConfigureNotify positions may be relative to WM decorations.
	TRANSLATE_COORDINATES :: 40
	x11_send(&n.wire, TRANSLATE_COORDINATES, 0, n.window, n.root, 0)
	r, ok := x11_answer(&n.wire)
	if !ok do return
	r.at += 4
	left, top := i32(i16(x11_u16(&r))), i32(i16(x11_u16(&r)))
	win.appearance.access.position = {left, top}
	area: i64
	for &o in outputs {
		dx := min(left + w, o.x + o.width) - max(left, o.x)
		dy := min(top + h, o.y + o.height) - max(top, o.y)
		o.inside = dx > 0 && dy > 0
		if o.inside && i64(dx) * i64(dy) > area {
			area, n.output = i64(dx) * i64(dy), o.id
		}
	}
}

pump_x11 :: proc(win: ^Window, timeout_ms: i32) -> bool {
	n := &win.native.x11
	timeout := timeout_ms
	// A question can already have read events that came before its answer.
	if x11_pending(&n.wire) ||
	   win.should_close ||
	   !win.native.minimized &&
		   (win.needs_redraw || win.resized) {
		timeout = 0
	}
	flush_x11(&n.wire)
	_, ok := poll_display(win, n.sock, timeout)
	if !ok do return false
	dispatch_x11(win)
	return n.open
}

dispatch_x11 :: proc(win: ^Window) {
	for !win.should_close {
		e := next_x11_event(&win.native.x11.wire) or_break
		x11_event(win, &e)
	}
}

x11_event :: proc(win: ^Window, e: ^X11_Event) {
	n := &win.native.x11
	kind := u8(e.kind) & 0x7f // Whoever sent it
	e.kind = X11_Kind(kind)
	if n.randr != 0 && (kind == n.randr_event || kind == n.randr_event + 1) {
		x11_outputs(win)
		w, h := buffer_size(win)
		x11_configure(win, i32(w), i32(h))
		position_x11_marquee(win)
		win.needs_redraw = true
		return
	}
	if n.keyboard_event != 0 && kind == n.keyboard_event {
		read_x11_layout(win)
		return
	}
	if e.kind == .Property && e.property.atom == n.resources {
		if scale := x11_scale(n); scale != win.scale {
			win.scale, win.resized, win.needs_redraw =
				scale, true, true
			w, h := buffer_size(win)
			x11_configure(win, i32(w), i32(h))
		}
		return
	}
	input := win.input
	#partial switch e.kind {
	case .Selection_Clear, .Selection_Request, .Selection, .Property:
		if e.kind == .Property {
			if e.property.window != n.window do return
			x11_frame_property(win, e.property.atom)
		}
		x11_selection_event(win, e)
	case .Message:
		if e.message.window != n.window do return
		x11_drag(win, &e.message)
		if e.message.type == n.protocols && e.detail == 32 && e.message.data[0] == n.delete_wm do close_request(win)
	case .Destroy:
		if e.words[2] == n.window do n.window, win.should_close = 0, true
	case .Map:
		if e.words[2] != n.window do return
		win.native.minimized = false
		resized(win)
	case .Unmap:
		if e.words[2] == n.window do win.native.minimized = true
	case .Configure:
		if e.configure.window != n.window do return
		x11_configure(win, i32(e.configure.width), i32(e.configure.height))
		position_x11_marquee(win)
		win.needs_redraw = true
	case .Expose:
		win.needs_redraw = true
		win.native.x11.exposed = true
	case .Focus_In, .Focus_Out:
		// A move can return focus to PointerRoot. The pointer still
		// crosses our window, but the gamepad must follow keyboard focus.
		INFERIOR, POINTER :: 2, 5
		if e.detail == POINTER || e.detail == INFERIOR do return
		keyboard_focus(win, e.kind == .Focus_In)
		focus_input_method(win)
		if e.kind == .Focus_Out do reset_compose(win)
	case .Key_Press, .Key_Release:
		if e.kind == .Key_Press do win.focused = true
		if input != nil do x11_key(win, &e.pointer)
		win.needs_redraw = true
	case .Enter, .Leave, .Motion, .Button_Press, .Button_Release:
		if input != nil do x11_pointer(win, input, &e.pointer)
		win.needs_redraw = true
	}
}

x11_pointer :: proc(
	win: ^Window,
	input: ^headless.Input,
	e: ^X11_Pointer,
) {
	input.mouse_x = f32(e.x) / pixel_scale(win)
	input.mouse_y = f32(e.y) / pixel_scale(win)
	input.mouse_inside =
		e.kind != .Leave &&
		e.x >= 0 &&
		e.y >= 0 &&
		i32(e.x) < i32(win.native.pixels.x) &&
		i32(e.y) < i32(win.native.pixels.y)
	if x11_frame_pointer(win, e) do return
	if e.kind != .Button_Press && e.kind != .Button_Release {
		motion_event(win)
		return
	}
	down := e.kind == .Button_Press
	mods := x11_modifiers(e.state)
	ctrl := keys.CONTROL <= mods
	switch e.detail {
	case 1:
		button_event(win, .Left, down, ctrl)
	case 2:
		button_event(win, .Middle, down, ctrl)
	case 3:
		button_event(win, .Right, down, ctrl)
	case 4, 5:
		if down {
			input.ctrl_down = ctrl
			input.shift_down = keys.SHIFT <= mods
			scroll_event(win, {0, e.detail == 4 ? -10 : 10})
		}
	case 6, 7:
		if down do scroll_event(win, {e.detail == 6 ? -10 : 10, 0})
	}
}

// --- Keyboard -------------------------------------------------

// Modifiers take the low byte, and the language the two bits above the buttons.
x11_modifiers :: proc(state: u16) -> keys.Modifiers {
	return transmute(keys.Modifiers)u32(state & 0xff)
}

open_x11_keyboard :: proc(win: ^Window) {
	n := &win.native.x11
	d := &n.wire
	op, event, ok := x11_extension(d, "XKEYBOARD")
	if !ok do return
	USE_EXTENSION, SELECT_EVENTS, PER_CLIENT_FLAGS :: 0, 1, 21
	OUR_KEYBOARD :: 0x100
	x11_send(d, op, USE_EXTENSION, 1)
	if _, used := x11_answer(d); !used do return
	n.keyboard, n.keyboard_event = op, event
	// A held key repeats its press alone, without a release each time.
	DETECTABLE_REPEAT :: 1
	x11_send(d, op, PER_CLIENT_FLAGS, OUR_KEYBOARD, DETECTABLE_REPEAT, DETECTABLE_REPEAT, 0, 0, 0)
	x11_answer(d)
	NEW_KEYBOARD, NEW_LAYOUT, KINDS_AND_SYMBOLS :: 1 << 0, 1 << 1, 1 << 0 | 1 << 1
	WHICH :: NEW_KEYBOARD | NEW_LAYOUT
	x11_send(d, op, SELECT_EVENTS, OUR_KEYBOARD | WHICH << 16, WHICH << 16, KINDS_AND_SYMBOLS | KINDS_AND_SYMBOLS << 16)
	read_x11_layout(win)
}

// The server has the same layout that Wayland sends as text, already worked out.
read_x11_layout :: proc(win: ^Window) {
	n := &win.native.x11
	GET_MAP, OUR_KEYBOARD, KINDS_AND_SYMBOLS :: 8, 0x100, 1 << 0 | 1 << 1
	x11_send(&n.wire, n.keyboard, GET_MAP, OUR_KEYBOARD | KINDS_AND_SYMBOLS << 16, 0, 0, 0, 0, 0)
	r, ok := x11_answer(&n.wire)
	if !ok do return
	k: keys.Keymap
	defer if !ok do keys.delete_keymap(&k)
	ok = false
	r.at = 15
	kinds := int(bus_byte(&r))
	r.at = 17
	first := int(bus_byte(&r))
	r.at = 20
	count := int(bus_byte(&r))
	r.at = 40
	for _ in 0 ..< kinds {
		mods := bus_byte(&r)
		r.at += 4
		levels, keeps := int(bus_byte(&r)), bus_byte(&r) != 0
		r.at += 1
		kind := keys.Kind{mods = x11_modifiers(u16(mods)), first = u16(len(k.levels))}
		start := r.at
		for i in 0 ..< levels {
			r.at = start + 8 * i
			active, mask, index := bus_byte(&r), bus_byte(&r), bus_byte(&r)
			level := keys.Level{mods = x11_modifiers(u16(mask)), index = index}
			r.at = start + 8 * levels + 4 * i
			if keeps do level.keeps = x11_modifiers(u16(bus_byte(&r)))
			if active != 0 do append(&k.levels, level)
		}
		r.at = start + (keeps ? 12 : 8) * levels
		kind.count = u16(len(k.levels)) - kind.first
		append(&k.kinds, kind)
		if r.bad do return
	}
	k.keys = make([]keys.Key, first + count)
	for &key in k.keys[first:] {
		of_kind: [4]u8
		for &it in of_kind do it = bus_byte(&r)
		about, width, total := bus_byte(&r), int(bus_byte(&r)), int(x11_u16(&r))
		groups := int(about & 15)
		start := u32(len(k.symbols))
		for _ in 0 ..< total do append(&k.symbols, keys.Symbol(bus_u32(&r)))
		if r.bad || groups > len(of_kind) || groups * width > total do return
		key.first, key.count = u16(len(k.groups)), u8(groups)
		key.redirect = about >> 4 & 3
		switch about >> 6 {
		case 1: key.beyond = .Clamp
		case 2: key.beyond = .Redirect
		}
		for kind, i in of_kind[:groups] {
			if int(kind) >= kinds do return
			append(&k.groups, keys.Group{kind = kind, count = u8(width), first = start + u32(i * width)})
		}
		k.count = max(k.count, groups)
	}
	if k.count == 0 do return
	close_keyboard(&win.native.keyboard)
	win.native.keyboard.layout = k
	ok = true
}

x11_key :: proc(win: ^Window, e: ^X11_Pointer) {
	if offer_to_input_method(win, e) do return
	take_x11_key(win, e^)
}

// A key that no input method wants
take_x11_key :: proc(win: ^Window, e: X11_Pointer) {
	k := &win.native.keyboard
	k.mods, k.group = x11_modifiers(e.state), int(e.state >> 13 & 3)
	show_modifiers(win)
	press_key(win, u32(e.detail), e.kind == .Key_Press)
}
