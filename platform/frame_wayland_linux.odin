#+private
package platform

import "../headless"
import "core:math"
import "core:sys/linux"

/*
Wayland leaves the edges to the program too. Eight small surfaces lie around the
window, one for each side and corner. They hold its shadow, and the pointer pulls
the window by them, so nothing inside the window has to give way.
*/
Shell_Frame :: struct {
	manager:      u32, // wl_subcompositor
	buffer:       u32,
	patches:      [8]Patch,
	size:         [2]u32, // Size of the window that the patches surround
	under:        int,    // The patch under the pointer, counted from one
	served:       bool,   // The desktop insists on its own frame
	hyprland:     bool,   // Calls every window maximised, to keep GTK from drawing a frame
	can:          bit_set[Capability;u32],
	next:         Toplevel_States,
	floating:     [2]u32, // Size to go back to
	serial:       u32, // Of the press on the bar
}

Patch :: struct {
	surface, role, viewport: u32,
	shown:                   bool,
}

Capability :: enum u32 {
	Menu       = 1,
	Maximize   = 2,
	Fullscreen = 3,
	Minimize   = 4,
}

Toplevel_State  :: enum u32 {
	Maximized    = 1,
	Fullscreen   = 2,
	Resizing     = 3,
	Activated    = 4,
	Tiled_Left   = 5,
	Tiled_Right  = 6,
	Tiled_Top    = 7,
	Tiled_Bottom = 8,
}
Toplevel_States :: bit_set[Toplevel_State;u32]

WL_SUBCOMPOSITOR_REQ_DESTROY        :: u32(0)
WL_SUBCOMPOSITOR_REQ_GET_SUBSURFACE :: u32(1)
WL_SUBSURFACE_REQ_DESTROY           :: u32(0)
WL_SUBSURFACE_REQ_SET_POSITION      :: u32(1)
WL_REGION_REQ_DESTROY               :: u32(0)
WL_REGION_REQ_ADD                   :: u32(1)
WP_VIEWPORT_REQ_SET_SOURCE          :: u32(1)
XDG_SURFACE_REQ_SET_GEOMETRY        :: u32(3)
XDG_TOPLEVEL_REQ_SHOW_MENU          :: u32(4)
XDG_TOPLEVEL_REQ_MOVE               :: u32(5)
XDG_TOPLEVEL_REQ_RESIZE             :: u32(6)
XDG_TOPLEVEL_REQ_SET_MAXIMIZED      :: u32(9)
XDG_TOPLEVEL_REQ_UNSET_MAXIMIZED    :: u32(10)
XDG_TOPLEVEL_REQ_SET_MINIMIZED      :: u32(13)
XDG_TOPLEVEL_EVT_CAPABILITIES       :: u32(3)
ZXDG_DECO_MODE_CLIENT               :: u32(1)
ZXDG_DECO_EVT_CONFIGURE             :: u32(0)

SHADOW :: 24 // How far the shadow reaches
PULL   :: 10 // How far outside the window its edges can be pulled

PATCH_EDGES := [8]Edges {
	{.Top, .Left}, {.Top}, {.Top, .Right}, {.Right},
	{.Bottom, .Right}, {.Bottom}, {.Bottom, .Left}, {.Left},
}

can_surround :: proc(n: ^Native_Window) -> bool {
	return n.shell_frame.manager != 0 && n.scaling.viewporter != 0 && n.marquee.shm_name != 0
}

// Where the edges can be pulled inside the window. Nowhere, if there are patches.
wayland_reach :: proc(n: ^Native_Window) -> f32 {
	return can_surround(n) ? 0 : EDGE_INSIDE
}

read_capabilities :: proc(win: ^Window, payload: []u8) {
	off := 0
	data, ok := wl_read_array(payload, &off)
	if !ok do return
	f := &win.native.shell_frame
	f.can = {}
	for value in words(data) {
		if value >= 1 && value <= 4 do f.can += {Capability(value)}
	}
	offer_buttons(win)
}

read_states :: proc(win: ^Window, payload: []u8, off: ^int) {
	data, ok := wl_read_array(payload, off)
	if !ok do return
	f := &win.native.shell_frame
	f.next = {}
	for value in words(data) {
		if value >= 1 && value <= 8 do f.next += {Toplevel_State(value)}
	}
}

@(private = "file")
words :: proc(data: []u8) -> []u32 {
	return (cast([^]u32)raw_data(data))[:len(data) / 4]
}

offer_buttons :: proc(win: ^Window) {
	f := &win.native.shell_frame
	win.frame.offered = {.Close}
	if .Minimize in f.can do win.frame.offered += {.Minimize}
	if .Maximize in f.can && win.fixed_size == {} do win.frame.offered += {.Maximize}
	win.needs_redraw = true
}

// States arrive before the configure event that they belong to.
apply_states :: proc(win: ^Window) {
	n := &win.native
	f, own := &n.shell_frame, &win.frame
	HELD :: Toplevel_States{.Maximized, .Fullscreen, .Tiled_Left, .Tiled_Right, .Tiled_Top, .Tiled_Bottom}
	was := own.maximized || own.covered || own.fixed != {} && !f.served
	own.maximized, own.covered = .Maximized in f.next && !f.hyprland, .Fullscreen in f.next
	own.fixed = {}
	if .Tiled_Top in f.next do own.fixed += {.Top}
	if .Tiled_Bottom in f.next do own.fixed += {.Bottom}
	if .Tiled_Left in f.next do own.fixed += {.Left}
	if .Tiled_Right in f.next do own.fixed += {.Right}
	held := f.next & HELD != {}
	if f.served do own.fixed = {.Top, .Bottom, .Left, .Right}
	// Leaving a maximised state, the desktop can leave the size to the program.
	if !held && was && n.pending_w == 0 && f.floating != {} do n.pending_w, n.pending_h = f.floating.x, f.floating.y
	if !held {
		f.floating = {win.width, win.height}
		if n.pending_w != 0 do f.floating = {n.pending_w, n.pending_h}
	}
}

// Send with the frame of the same size, so that both change together.
surround_window :: proc(win: ^Window) -> bool {
	n := &win.native
	f, w := &n.shell_frame, &n.wire
	if !win.frame.on || !can_surround(n) do return true
	size := [2]u32{win.width, win.height}
	resized := f.size != size
	if resized {
		f.size = size
		if !wl_send_words(w, n.xdg_surface_id, XDG_SURFACE_REQ_SET_GEOMETRY, {0, 0, size.x, size.y}) do return false
	}
	floats := frame_visible(win) && !win.frame.maximized
	for &p, i in f.patches {
		shown := floats && PATCH_EDGES[i] & win.frame.fixed == {}
		if !shown {
			if p.shown {
				wl_send_words(w, p.surface, WL_SURFACE_REQ_ATTACH, {0, 0, 0})
				wl_send_words(w, p.surface, WL_SURFACE_REQ_COMMIT, nil)
				p.shown = false
			}
			continue
		}
		if p.shown && !resized do continue
		if p.surface == 0 && !make_patch(n, i) do return false
		r := patch_rect(size, i)
		wl_send_words(w, p.role, WL_SUBSURFACE_REQ_SET_POSITION, {u32(i32(r.x)), u32(i32(r.y))})
		wl_send_words(w, p.viewport, WP_VIEWPORT_REQ_SET_DESTINATION, {u32(r.w), u32(r.h)})
		if !p.shown {
			wl_send_words(w, p.surface, WL_SURFACE_REQ_ATTACH, {f.buffer, 0, 0})
			wl_send_words(w, p.surface, WL_SURFACE_REQ_DAMAGE, {0, 0, 1 << 20, 1 << 20})
		}
		if !wl_send_words(w, p.surface, WL_SURFACE_REQ_COMMIT, nil) do return false
		p.shown = true
	}
	return true
}

patch_rect :: proc(size: [2]u32, i: int) -> headless.Rect {
	e := PATCH_EDGES[i]
	r := headless.Rect{0, 0, f32(size.x), f32(size.y)}
	if .Left in e do r.x, r.w = -SHADOW, SHADOW
	if .Right in e do r.x, r.w = f32(size.x), SHADOW
	if .Top in e do r.y, r.h = -SHADOW, SHADOW
	if .Bottom in e do r.y, r.h = f32(size.y), SHADOW
	return r
}

// One small picture serves all eight. Its middle is stretched along the sides.
@(private = "file")
DETAIL :: 2
@(private = "file")
SIDE   :: 2*SHADOW*DETAIL + 4

@(private = "file")
draw_shadow :: proc(n: ^Native_Window) -> bool {
	f, w := &n.shell_frame, &n.wire
	if f.buffer != 0 do return true
	if n.marquee.shm == 0 {
		n.marquee.shm = wl_alloc_id(w)
		if !wl_send_bind(w, n.registry_id, n.marquee.shm_name, "wl_shm", 1, n.marquee.shm) do return false
	}
	BYTES :: SIDE * SIDE * 4
	fd, err := linux.memfd_create("shadow", {.CLOEXEC})
	if err != .NONE do return false
	defer linux.close(fd)
	if linux.ftruncate(fd, BYTES) != .NONE do return false
	addr, issue := linux.mmap(0, BYTES, {.READ, .WRITE}, {.SHARED}, fd)
	if issue != .NONE do return false
	defer linux.munmap(addr, BYTES)
	pixels := (cast([^]u32)addr)[:SIDE * SIDE]
	for &pixel, i in pixels {
		// Distance from the window, in logical units
		reach :: proc(v: int) -> f32 {
			at := f32(v) + 0.5
			return max(SHADOW * DETAIL - at, at - (SIDE - SHADOW * DETAIL), 0) / DETAIL
		}
		x, y := reach(i % SIDE), reach(i / SIDE)
		d := math.sqrt(x * x + y * y)
		fade := max(0, 1 - d / SHADOW)
		alpha := 0.26 * fade * fade * fade
		// A thin line keeps a light window apart from a light one behind it.
		if d < 1 do alpha += 0.16
		pixel = u32(alpha * 255 + 0.5) << 24
	}
	pool := wl_alloc_id(w)
	f.buffer = wl_alloc_id(w)
	return wl_send_words(w, n.marquee.shm, 0, {pool, BYTES}, {i32(fd)}) &&
	       wl_send_words(w, pool, 0, {f.buffer, 0, SIDE, SIDE, SIDE * 4, 0}) &&
	       wl_send_words(w, pool, 1, nil)
}

@(private = "file")
make_patch :: proc(n: ^Native_Window, i: int) -> bool {
	f, w := &n.shell_frame, &n.wire
	if !draw_shadow(n) do return false
	p, e := &f.patches[i], PATCH_EDGES[i]
	p.surface, p.role, p.viewport = wl_alloc_id(w), wl_alloc_id(w), wl_alloc_id(w)
	region := wl_alloc_id(w)
	// Only the part next to the window answers the pointer.
	WIDE :: 1 << 20
	hit := [4]u32{0, 0, WIDE, WIDE}
	if .Left in e do hit[0] = SHADOW - PULL
	if .Right in e do hit[2] = PULL
	if .Top in e do hit[1] = SHADOW - PULL
	if .Bottom in e do hit[3] = PULL
	fixed :: proc(v: f32) -> u32 {return u32(i32(v * 256))}
	from :: proc(low, high: bool) -> (at, length: f32) {
		if low do return 0, SHADOW * DETAIL
		if high do return SIDE - SHADOW * DETAIL, SHADOW * DETAIL
		return SIDE/2 - 0.5, 1
	}
	x, sw := from(.Left in e, .Right in e)
	y, sh := from(.Top in e, .Bottom in e)
	return wl_send_words(w, n.compositor_id, WL_COMPOSITOR_REQ_CREATE_SURFACE, {p.surface}) &&
	       wl_send_words(w, f.manager, WL_SUBCOMPOSITOR_REQ_GET_SUBSURFACE, {p.role, p.surface, n.surface_id}) &&
	       wl_send_words(w, n.scaling.viewporter, WP_VIEWPORTER_REQ_GET_VIEWPORT, {p.viewport, p.surface}) &&
	       wl_send_words(w, p.viewport, WP_VIEWPORT_REQ_SET_SOURCE, {fixed(x), fixed(y), fixed(sw), fixed(sh)}) &&
	       wl_send_words(w, n.compositor_id, WL_COMPOSITOR_REQ_CREATE_REGION, {region}) &&
	       wl_send_words(w, region, WL_REGION_REQ_ADD, hit[:]) &&
	       wl_send_words(w, p.surface, WL_SURFACE_REQ_SET_INPUT_REGION, {region}) &&
	       wl_send_words(w, region, WL_REGION_REQ_DESTROY, nil)
}

release_frame :: proc(n: ^Native_Window) {
	f, w := &n.shell_frame, &n.wire
	for &p in f.patches {
		if p.surface == 0 do continue
		wl_send_words(w, p.viewport, WP_VIEWPORT_REQ_DESTROY, nil)
		wl_send_words(w, p.role, WL_SUBSURFACE_REQ_DESTROY, nil)
		wl_send_words(w, p.surface, WL_SURFACE_REQ_DESTROY, nil)
		p = {}
	}
	if f.buffer != 0 do wl_send_words(w, f.buffer, WL_BUFFER_REQ_DESTROY, nil)
	if f.manager != 0 do wl_send_words(w, f.manager, WL_SUBCOMPOSITOR_REQ_DESTROY, nil)
	f.buffer, f.manager = 0, 0
}

// Whether an event about the pointer was for one of the patches.
patch_pointer :: proc(win: ^Window, opcode: u32, payload: []u8) -> bool {
	n := &win.native
	f := &n.shell_frame
	off := 0
	switch opcode {
	case WL_POINTER_EVT_ENTER:
		serial, _ := wl_read_u32(payload, &off)
		surface, ok := wl_read_u32(payload, &off)
		if !ok || surface == 0 do return false
		for p, i in f.patches {
			if p.surface != surface do continue
			f.under = i + 1
			n.pointer_serial = serial
			follow_patch(win, payload, &off)
			return true
		}
		f.under = 0
		return false
	case WL_POINTER_EVT_LEAVE:
		if f.under == 0 do return false
		f.under, win.frame.edges = 0, {}
		return true
	case WL_POINTER_EVT_MOTION:
		if f.under == 0 do return false
		wl_read_u32(payload, &off)
		follow_patch(win, payload, &off)
		return true
	case WL_POINTER_EVT_BUTTON:
		if f.under == 0 do return false
		serial, _ := wl_read_u32(payload, &off)
		wl_read_u32(payload, &off)
		button, _ := wl_read_u32(payload, &off)
		state, ok := wl_read_u32(payload, &off)
		if ok && button == EVDEV_BTN_LEFT && state == WL_POINTER_BUTTON_PRESSED do wayland_resize(win, win.frame.edges, serial)
		return true
	}
	return f.under != 0
}

@(private = "file")
follow_patch :: proc(win: ^Window, payload: []u8, off: ^int) {
	f := &win.native.shell_frame
	fx, ok1 := wl_read_i32(payload, off)
	fy, ok2 := wl_read_i32(payload, off)
	if !ok1 || !ok2 do return
	r := patch_rect(f.size, f.under - 1)
	edges := frame_edges(win, r.x + f32(fx) / 256, r.y + f32(fy) / 256, 0)
	win.frame.edges = edges
	send_wayland_cursor(win, edge_cursor(edges))
}

wayland_resize :: proc(win: ^Window, edges: Edges, serial: u32) {
	if edges == {} do return
	n := &win.native
	value: u32
	if .Top in edges do value |= 1
	if .Bottom in edges do value |= 2
	if .Left in edges do value |= 4
	if .Right in edges do value |= 8
	wl_send_words(&n.wire, n.xdg_toplevel_id, XDG_TOPLEVEL_REQ_RESIZE, {n.seat_id, serial, value})
	wl_wire_flush(&n.wire)
}

wayland_move :: proc(win: ^Window) {
	n := &win.native
	wl_send_words(&n.wire, n.xdg_toplevel_id, XDG_TOPLEVEL_REQ_MOVE, {n.seat_id, n.shell_frame.serial})
	wl_wire_flush(&n.wire)
}

// Follow the pointer inside the window. True if it is on an edge, or takes the window along.
wayland_frame_motion :: proc(win: ^Window) -> bool {
	i := win.input
	if !win.frame.on do return false
	if drags_bar(win, i.mouse_x, i.mouse_y) {
		wayland_move(win)
		return true
	}
	edges := i.mouse_down ? {} : frame_edges(win, i.mouse_x, i.mouse_y, wayland_reach(&win.native))
	if edges != win.frame.edges {
		win.frame.edges = edges
		apply_wayland_cursor(win)
	}
	return edges != {}
}

// A press or a release on the bar or an edge. True if it was for the frame alone.
wayland_frame_button :: proc(win: ^Window, button: Button, down: bool, ms, serial: u32) -> bool {
	n, i := &win.native, win.input
	if !win.frame.on do return false
	if !down {
		if button == .Left do win.frame.held = false
		return false
	}
	x, y := i.mouse_x, i.mouse_y
	if button == .Left {
		if edges := frame_edges(win, x, y, wayland_reach(n)); edges != {} {
			wayland_resize(win, edges, serial)
			return true
		}
	}
	if frame_part(win, x, y) != .Bar do return false
	#partial switch button {
	case .Left:
		n.shell_frame.serial = serial
		if press_bar(win, x, y, ms, serial) && .Maximize in win.frame.offered do _set_maximized(win, !win.frame.maximized)
	case .Right:
		if .Menu not_in n.shell_frame.can do return false
		wl_send_words(&n.wire, n.xdg_toplevel_id, XDG_TOPLEVEL_REQ_SHOW_MENU, {n.seat_id, serial, u32(i32(x)), u32(i32(y))})
		wl_wire_flush(&n.wire)
		return true
	}
	return false
}
