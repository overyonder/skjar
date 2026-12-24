#+private
package platform

/*
On X11 the window manager moves and resizes the window once it is asked to. It
draws no frame of its own if the program's hints say so. The edges to pull lie
just inside the window.
*/
X11_Frame :: struct {
	atoms: [Frame_Atom]u32,
	menu:  bool,
}

Frame_Atom :: enum {
	Hints,
	Supported,
	Move_Resize,
	State,
	Vertical,
	Horizontal,
	Fullscreen,
	Actions,
	Action_Minimize,
	Action_Maximize,
	Show_Menu,
}

@(private = "file")
NAMES := [Frame_Atom]string {
	.Hints           = "_MOTIF_WM_HINTS",
	.Supported       = "_NET_SUPPORTED",
	.Move_Resize     = "_NET_WM_MOVERESIZE",
	.State           = "_NET_WM_STATE",
	.Vertical        = "_NET_WM_STATE_MAXIMIZED_VERT",
	.Horizontal      = "_NET_WM_STATE_MAXIMIZED_HORZ",
	.Fullscreen      = "_NET_WM_STATE_FULLSCREEN",
	.Actions         = "_NET_WM_ALLOWED_ACTIONS",
	.Action_Minimize = "_NET_WM_ACTION_MINIMIZE",
	.Action_Maximize = "_NET_WM_ACTION_MAXIMIZE_VERT",
	.Show_Menu       = "_GTK_SHOW_WINDOW_MENU",
}

// Call before the window is mapped. Without a window manager that can move it,
// the window keeps whatever frame it would have had.
open_x11_frame :: proc(win: ^Window) {
	n := &win.native.x11
	if !win.frame.on do return
	a := &n.frame.atoms
	if !x11_atoms(&n.wire, ([^]string)(&NAMES)[:len(NAMES)], ([^]u32)(a)[:len(a)]) do return
	supported := read_atoms(n, n.root, a[.Supported])
	has :: proc(list: []u32, atom: u32) -> bool {
		for it in list do if it == atom do return true
		return false
	}
	if !has(supported, a[.Move_Resize]) {
		win.frame.on = false
		return
	}
	n.frame.menu = has(supported, a[.Show_Menu])
	win.frame.offered = {.Close}
	if has(supported, a[.Action_Minimize]) do win.frame.offered += {.Minimize}
	if has(supported, a[.Vertical]) do win.frame.offered += {.Maximize}
	DECORATIONS :: 2
	change_property_words(&n.wire, n.window, a[.Hints], a[.Hints], DECORATIONS, 0, 0, 0, 0)
}

@(private = "file")
read_atoms :: proc(n: ^X11_Window, window, property: u32) -> []u32 {
	p, ok := get_property(&n.wire, window, property, 4096)
	return ok && p.type == XA_ATOM ? property_words(p) : nil
}

// The window manager says what state it has put the window in, and what it allows.
x11_frame_property :: proc(win: ^Window, atom: u32) {
	n := &win.native.x11
	a := &n.frame.atoms
	if !win.frame.on || atom != a[.State] && atom != a[.Actions] do return
	list := read_atoms(n, n.window, atom)
	if atom == a[.State] {
		vertical, horizontal, full: bool
		for it in list {
			vertical |= it == a[.Vertical]
			horizontal |= it == a[.Horizontal]
			full |= it == a[.Fullscreen]
		}
		win.frame.maximized, win.frame.covered = vertical && horizontal, full
	} else if list != nil {
		win.frame.offered = {.Close}
		for it in list {
			if it == a[.Action_Minimize] do win.frame.offered += {.Minimize}
			if it == a[.Action_Maximize] && win.fixed_size == {} do win.frame.offered += {.Maximize}
		}
	}
	win.needs_redraw = true
}

@(private)
tell_window_manager :: proc(n: ^X11_Window, message: u32, data: [5]u32) {
	send_message(&n.wire, n.root, 1 << uint(X11_Mask.Substructure_Notify) | 1 << uint(X11_Mask.Substructure_Redirect), n.window, message, data)
	flush_x11(&n.wire)
}

// The window manager can only follow the pointer once we have let go of it.
let_go_of_pointer :: proc(n: ^X11_Window) {
	UNGRAB_POINTER :: 27
	x11_send(&n.wire, UNGRAB_POINTER, 0, 0)
}

@(private = "file")
move_or_resize :: proc(win: ^Window, edges: Edges, left, top: i32) {
	n := &win.native.x11
	direction := u32(8) // Move
	switch edges {
	case {.Top, .Left}:     direction = 0
	case {.Top}:            direction = 1
	case {.Top, .Right}:    direction = 2
	case {.Right}:          direction = 3
	case {.Bottom, .Right}: direction = 4
	case {.Bottom}:         direction = 5
	case {.Bottom, .Left}:  direction = 6
	case {.Left}:           direction = 7
	}
	let_go_of_pointer(n)
	tell_window_manager(n, n.frame.atoms[.Move_Resize], {u32(left), u32(top), direction, 1, 1})
}

// True if the event was for the frame alone.
x11_frame_pointer :: proc(win: ^Window, m: ^X11_Pointer) -> bool {
	i, f, n := win.input, &win.frame, &win.native.x11
	if !f.on do return false
	#partial switch m.kind {
	case .Leave:
		f.edges = {}
	case .Motion:
		from := f.press
		if drags_bar(win, i.mouse_x, i.mouse_y) {
			// The release goes to the window manager. Start where the press was.
			button_event(win, .Left, false, false)
			scale := pixel_scale(win)
			move_or_resize(win, {}, i32(m.root_x) - i32((i.mouse_x - from.x) * scale), i32(m.root_y) - i32((i.mouse_y - from.y) * scale))
			return true
		}
		edges := i.mouse_down ? {} : frame_edges(win, i.mouse_x, i.mouse_y, EDGE_INSIDE)
		if edges != f.edges {
			f.edges = edges
			apply_x11_cursor(win)
		}
		if edges != {} do i.mouse_inside = false
	case .Button_Release:
		if m.detail == 1 do f.held = false
	case .Button_Press:
		if m.detail == 1 {
			if edges := frame_edges(win, i.mouse_x, i.mouse_y, EDGE_INSIDE); edges != {} {
				move_or_resize(win, edges, i32(m.root_x), i32(m.root_y))
				return true
			}
		}
		if frame_part(win, i.mouse_x, i.mouse_y) != .Bar do return false
		switch m.detail {
		case 1:
			if press_bar(win, i.mouse_x, i.mouse_y, m.time, 0) && .Maximize in f.offered do _set_maximized(win, !f.maximized)
		case 3:
			if !n.frame.menu do return false
			let_go_of_pointer(n)
			tell_window_manager(n, n.frame.atoms[.Show_Menu], {0, u32(i32(m.root_x)), u32(i32(m.root_y)), 0, 0})
			return true
		}
	}
	return false
}

_minimize :: proc(win: ^Window) {
	n := &win.native
	if n.x11.open {
		ICONIC :: 3
		tell_window_manager(&n.x11, x11_atom(&n.x11.wire, "WM_CHANGE_STATE"), {0 = ICONIC})
		return
	}
	wl_send_words(&n.wire, n.xdg_toplevel_id, XDG_TOPLEVEL_REQ_SET_MINIMIZED, nil)
	wl_wire_flush(&n.wire)
}

_set_maximized :: proc(win: ^Window, on: bool) {
	n := &win.native
	if n.x11.open {
		n.x11.maximize = on
		if !n.mapped do return
		a := &n.x11.frame.atoms
		tell_window_manager(&n.x11, a[.State], {u32(on), a[.Vertical], a[.Horizontal], 1, 0})
		return
	}
	wl_send_words(&n.wire, n.xdg_toplevel_id, on ? XDG_TOPLEVEL_REQ_SET_MAXIMIZED : XDG_TOPLEVEL_REQ_UNSET_MAXIMIZED, nil)
	wl_wire_flush(&n.wire)
}
