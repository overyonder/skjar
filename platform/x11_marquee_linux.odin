#+build linux
#+private
package platform

import "core:sync"

// A window without a frame occupies only the selected monitor. It takes no
// input, so clicks and focus stay with the active window.
X11_Marquee :: struct {
	window:     u32,
	target:     Marquee_Target,
	key:        u64,
	w, h:       int, // The picture's own size
	background: u32,
	pixels:     u32,
	src, dst:   u32,
	format:     u32, // How RENDER calls the screen's pixels
}

find_x11_drawing :: proc(n: ^X11_Window) {
	QUERY_VERSION, QUERY_FORMATS :: 0, 1
	d := &n.wire
	if !d.true_color do return
	op, _, ok := x11_extension(d, "SHAPE")
	if !ok do return
	x11_send(d, op, QUERY_VERSION)
	r: Bus_Reader
	r, ok = x11_answer(d)
	if !ok do return
	major, minor := x11_u16(&r), x11_u16(&r)
	if major == 1 && minor < 1 do return
	n.shape = op
	op, _, ok = x11_extension(d, "RENDER")
	if !ok do return
	x11_send(d, op, QUERY_VERSION, 0, 11)
	r, ok = x11_answer(d)
	if !ok || bus_u32(&r) == 0 && bus_u32(&r) < 6 do return
	x11_send(d, op, QUERY_FORMATS)
	r, ok = x11_answer(d)
	if !ok do return
	formats, screens := int(bus_u32(&r)), int(bus_u32(&r))
	r.at = 32 + formats * 28
	for _ in 0 ..< screens {
		depths := int(bus_u32(&r))
		r.at += 4
		for _ in 0 ..< depths {
			r.at += 2
			visuals := int(x11_u16(&r))
			r.at += 4
			for _ in 0 ..< visuals {
				visual, format := bus_u32(&r), bus_u32(&r)
				if visual == d.visual do n.marquee.format = format
			}
			if r.bad do return
		}
	}
	if n.marquee.format == 0 do return
	n.render = op
	n.can_show_marquee = n.randr != 0
}

create_x11_pixmap :: proc(d: ^X11, w, h: u32) -> u32 {
	CREATE_PIXMAP :: 53
	id := new_x11_id(d)
	x11_send(d, CREATE_PIXMAP, 24, id, d.root, two(w, h))
	return id
}

free_x11_pixmap :: proc(d: ^X11, id: u32) {
	FREE_PIXMAP :: 54
	x11_send(d, FREE_PIXMAP, 0, id)
}

destroy_x11_window :: proc(d: ^X11, id: u32) {
	DESTROY_WINDOW :: 4
	x11_send(d, DESTROY_WINDOW, 0, id)
}

raise_x11_window :: proc(d: ^X11, id: u32) {
	CONFIGURE_WINDOW, STACK_MODE, ABOVE :: 12, 1 << 6, 0
	x11_send(d, CONFIGURE_WINDOW, 0, id, STACK_MODE, ABOVE)
	map_x11_window(d, id)
}

// An empty input shape
pass_clicks :: proc(n: ^X11_Window, window: u32) {
	RECTANGLES, SET, INPUT :: 1, 0, 2
	x11_send(&n.wire, n.shape, RECTANGLES, SET | INPUT << 8, window, 0)
}

close_x11_marquee :: proc(n: ^Native_Window) {
	FREE_PICTURE :: 7
	d, m := &n.x11.wire, &n.x11.marquee
	if m.window != 0 {
		destroy_x11_window(d, m.window)
		x11_send(d, n.x11.render, FREE_PICTURE, m.src)
		x11_send(d, n.x11.render, FREE_PICTURE, m.dst)
		free_x11_pixmap(d, m.pixels)
		free_x11_pixmap(d, m.background)
	}
	m^ = {
		format = m.format,
	}
}

x11_target_output :: proc(
	win: ^Window,
	target: Marquee_Target,
) -> ^Scale_Output {
	for &o in win.native.scaling.outputs {
		if o.id == target.id &&
		   !o.inside &&
		   int(o.width) == target.w &&
		   int(o.height) == target.h {
			return &o
		}
	}
	return nil
}

// Keep a still image when an unrelated screen changes. An unplug or
// moving the main window onto the marquee monitor must immediately hide it.
position_x11_marquee :: proc(win: ^Window) {
	n := &win.native.x11
	m := &n.marquee
	if m.window == 0 do return
	if o := x11_target_output(win, m.target); o != nil {
		CONFIGURE_WINDOW, X, Y :: 12, 1 << 0, 1 << 1
		x11_send(&n.wire, CONFIGURE_WINDOW, 0, m.window, X | Y, u32(o.x), u32(o.y))
	} else {
		hide_marquee(win)
	}
}

// Keep the scaled picture on the X server as the window background.
// Expose events then need neither a fresh decode nor another upload.
open_x11_marquee :: proc(
	win: ^Window,
	t: Marquee_Target,
	key: u64,
	f: ^Marquee_Frame,
) -> bool {
	n := &win.native.x11
	d, m := &n.wire, &n.marquee
	o := x11_target_output(win, t)
	if o == nil || !n.can_show_marquee do return false
	w, h := u32(t.w), u32(t.h)
	m.target, m.key, m.w, m.h = t, key, f.w, f.h
	m.pixels = create_x11_pixmap(d, u32(f.w), u32(f.h))
	m.background = create_x11_pixmap(d, w, h)
	CREATE_PICTURE, SET_TRANSFORM, SET_FILTER :: 4, 28, 30
	m.src, m.dst = new_x11_id(d), new_x11_id(d)
	x11_send(d, n.render, CREATE_PICTURE, m.src, m.pixels, m.format, 0)
	x11_send(d, n.render, CREATE_PICTURE, m.dst, m.background, m.format, 0)
	ONE :: 1 << 16
	x11_send(d, n.render, SET_TRANSFORM, m.src, u32(f64(f.w) / f64(w) * ONE), 0, 0, 0, u32(f64(f.h) / f64(h) * ONE), 0, 0, 0, ONE)
	filter := "bilinear"
	x11_send_bytes(d, n.render, SET_FILTER, {m.src, u32(len(filter))}, transmute([]u8)filter)
	m.window = create_x11_window(d, o.x, o.y, w, h, m.background)
	change_property(d, m.window, XA_WM_NAME, XA_STRING, transmute([]u8)string("Marquee"))
	TAKES_KEYS :: 1 << 0
	change_property_words(d, m.window, XA_WM_HINTS, XA_WM_HINTS, TAKES_KEYS, 0, 0, 0, 0, 0, 0, 0, 0)
	pass_clicks(n, m.window)
	return true
}

present_x11_marquee :: proc(
	win: ^Window,
	t: Marquee_Target,
	key: u64,
) -> bool {
	n := &win.native
	d, m := &n.x11.wire, &n.x11.marquee
	if m.target != t || m.key != key do close_x11_marquee(n)
	f := sync.atomic_exchange(&n.marquee.pending, nil)
	if f == nil do return true
	defer return_marquee(f)
	if t.id == 0 || key == 0 || f.key != key do return true
	if m.window != 0 && (m.w != f.w || m.h != f.h) do close_x11_marquee(n)
	first := m.window == 0
	if first && !open_x11_marquee(win, t, key, f) do return false
	put_image(d, m.pixels, f.pixels, f.w, f.h)
	COMPOSITE, SOURCE, CLEAR_AREA :: 8, 1, 61
	x11_send(d, n.x11.render, COMPOSITE, SOURCE, m.src, 0, m.dst, 0, 0, 0, two(t.w, t.h))
	if first do raise_x11_window(d, m.window)
	else do x11_send(d, CLEAR_AREA, 0, m.window, 0, 0)
	return flush_x11(d)
}
