#+build linux
package platform

import "core:sys/linux"
import x "vendor:x11/xlib"

// Layer shell puts the notice above fullscreen programs on the output in use.
// Desktops without it, such as GNOME, can't show one.
Notice :: struct {
	surface, role, viewport, buffer: u32,
	size:                            [2]u32, // Pixels
	extent:                          [2]u32, // Logical units
	fd:                              linux.Fd,
	pixels:                          []u32,
	window:                          x.Window,
	picture:                         x.Pixmap,
}

@(private)
notice_margin :: 56

show_notice :: proc(win: ^Window, pixels: []u32, w, h: int, scale: f32) -> bool {
	hide_notice(win)
	n := &win.native
	c := &n.notice
	c.size = {u32(w), u32(h)}
	if n.x11.display != nil do return show_x11_notice(n, pixels)
	m, wire := &n.marquee, &n.wire
	if m.shell_name == 0 || m.shm_name == 0 || n.scaling.viewporter == 0 || !bind_layer_shell(n) do return false
	bytes := uint(w*h*4)
	fd, err := linux.memfd_create("notice", {.CLOEXEC})
	if err != .NONE do return false
	c.fd = fd
	if linux.ftruncate(fd, i64(bytes)) != .NONE {
		linux.close(fd)
		return false
	}
	addr, issue := linux.mmap(0, bytes, {.READ, .WRITE}, {.SHARED}, fd)
	if issue != .NONE {
		linux.close(fd)
		return false
	}
	c.pixels = (cast([^]u32)addr)[:w*h]
	copy(c.pixels, pixels)
	c.extent = {u32(f32(w)/scale), u32(f32(h)/scale)}
	pool, region := wl_alloc_id(wire), wl_alloc_id(wire)
	c.surface, c.role, c.viewport, c.buffer = wl_alloc_id(wire), wl_alloc_id(wire), wl_alloc_id(wire), wl_alloc_id(wire)
	OVERLAY, BOTTOM, ARGB8888 :: 3, 2, 0
	args: [32]u32
	args[0], args[1], args[2], args[3] = c.role, c.surface, 0, OVERLAY
	count := 4
	if !wl_append_string_words(args[:], &count, "notice") do return false
	// The empty input region and the lack of keyboard interactivity leave the
	// pointer, the keys and the focus with the program underneath.
	return wl_send_words(wire, m.shm, 0, {pool, u32(bytes)}, {i32(fd)}) &&
	       wl_send_words(wire, pool, 0, {c.buffer, 0, c.size.x, c.size.y, c.size.x*4, ARGB8888}) &&
	       wl_send_words(wire, pool, 1, nil) &&
	       wl_send_words(wire, n.compositor_id, WL_COMPOSITOR_REQ_CREATE_SURFACE, {c.surface}) &&
	       wl_send_words(wire, m.shell, 0, args[:count]) &&
	       wl_send_words(wire, n.scaling.viewporter, WP_VIEWPORTER_REQ_GET_VIEWPORT, {c.viewport, c.surface}) &&
	       wl_send_words(wire, c.viewport, WP_VIEWPORT_REQ_SET_DESTINATION, {c.extent.x, c.extent.y}) &&
	       wl_send_words(wire, n.compositor_id, WL_COMPOSITOR_REQ_CREATE_REGION, {region}) &&
	       wl_send_words(wire, c.surface, WL_SURFACE_REQ_SET_INPUT_REGION, {region}) &&
	       wl_send_words(wire, region, 0, nil) &&
	       wl_send_words(wire, c.role, 0, {c.extent.x, c.extent.y}) &&
	       wl_send_words(wire, c.role, 1, {BOTTOM}) &&
	       wl_send_words(wire, c.role, 2, {0xffff_ffff}) &&
	       wl_send_words(wire, c.role, 3, {0, 0, notice_margin, 0}) &&
	       wl_send_words(wire, c.role, 4, {0}) &&
	       wl_send_words(wire, c.surface, WL_SURFACE_REQ_COMMIT, nil)
}

hide_notice :: proc(win: ^Window) {
	if win == nil do return
	n := &win.native
	c, wire := &n.notice, &n.wire
	if c.window != 0 {
		x.DestroyWindow(n.x11.display, c.window)
		x.FreePixmap(n.x11.display, c.picture)
		x.Flush(n.x11.display)
	}
	if c.surface != 0 && !wire.errored {
		wl_send_words(wire, c.viewport, WP_VIEWPORT_REQ_DESTROY, nil)
		wl_send_words(wire, c.role, 7, nil)
		wl_send_words(wire, c.surface, WL_SURFACE_REQ_DESTROY, nil)
		wl_send_words(wire, c.buffer, WL_BUFFER_REQ_DESTROY, nil)
	}
	if c.pixels != nil {
		linux.munmap(raw_data(c.pixels), uint(len(c.pixels)*4))
		linux.close(c.fd)
	}
	c^ = {}
}

@(private)
notice_event :: proc(win: ^Window, obj, op: u32, payload: []u8) -> bool {
	n := &win.native
	c, wire := &n.notice, &n.wire
	if obj == c.surface || obj == c.buffer do return true
	if obj != c.role do return false
	if op != 0 { // Closed by the compositor
		hide_notice(win)
		return true
	}
	off := 0
	if serial, ok := wl_read_u32(payload, &off); ok {
		wl_send_words(wire, c.role, 6, {serial})
		wl_send_words(wire, c.surface, WL_SURFACE_REQ_ATTACH, {c.buffer, 0, 0})
		wl_send_words(wire, c.surface, WL_SURFACE_REQ_DAMAGE, {0, 0, c.extent.x, c.extent.y})
		wl_send_words(wire, c.surface, WL_SURFACE_REQ_COMMIT, nil)
	}
	return true
}

// An override-redirect window goes above the others without taking the focus.
// Its input shape is empty, so clicks reach the program underneath.
@(private = "file")
show_x11_notice :: proc(n: ^Native_Window, pixels: []u32) -> bool {
	d, c := n.x11.display, &n.notice
	if !n.x11.can_show_marquee do return false
	screen := x.DefaultScreen(d)
	visual := x.DefaultVisual(d, screen)
	image := x.CreateImage(d, visual, 24, .ZPixmap, 0, nil, c.size.x, c.size.y, 32, i32(c.size.x*4))
	if image == nil do return false
	c.picture = x.CreatePixmap(d, n.x11.root, c.size.x, c.size.y, 24)
	image.data = raw_data(pixels)
	x.PutImage(d, c.picture, x.DefaultGC(d, screen), image, 0, 0, 0, 0, c.size.x, c.size.y)
	image.data = nil
	x.DestroyImage(image)
	// Use the screen that the pointer is on.
	root, child: x.Window
	px, py, wx, wy: i32
	mask: x.InputMask
	x.QueryPointer(d, n.x11.root, &root, &child, &px, &py, &wx, &wy, &mask)
	left, top, width, height := i32(0), i32(0), x.DisplayWidth(d, screen), x.DisplayHeight(d, screen)
	for o in n.scaling.outputs {
		if px < o.x || py < o.y || px >= o.x+i32(o.width) || py >= o.y+i32(o.height) do continue
		left, top, width, height = o.x, o.y, i32(o.width), i32(o.height)
		break
	}
	attr := x.XSetWindowAttributes{override_redirect = true, background_pixmap = c.picture}
	c.window = x.CreateWindow(d, n.x11.root, left+(width-i32(c.size.x))/2, top+height-i32(c.size.y)-notice_margin, c.size.x, c.size.y, 0, 24,
		.InputOutput, visual, {.CWOverrideRedirect, .CWBackPixmap}, &attr)
	if c.window == 0 do return false
	SHAPE_INPUT :: 2
	XShapeCombineRectangles(d, c.window, SHAPE_INPUT, 0, 0, nil, 0, 0, 0)
	x.MapRaised(d, c.window)
	x.Flush(d)
	return true
}
