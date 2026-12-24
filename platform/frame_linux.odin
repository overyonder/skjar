#+private
package platform

import x "vendor:x11/xlib"

/*
On X11 the window manager moves and resizes the window once it is asked to. It
draws no frame of its own if the program's hints say so. The edges to pull lie
just inside the window.
*/
X11_Frame :: struct {
	atoms: [Frame_Atom]x.Atom,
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
NAMES := [Frame_Atom]cstring {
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
	for name, atom in NAMES do n.frame.atoms[atom] = x.InternAtom(n.display, name, false)
	a := &n.frame.atoms
	supported := read_atoms(n, n.root, a[.Supported])
	defer x.Free(raw_data(supported))
	has :: proc(list: []x.Atom, atom: x.Atom) -> bool {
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
	hints := [5]uint{DECORATIONS, 0, 0, 0, 0}
	x.ChangeProperty(n.display, n.window, a[.Hints], a[.Hints], 32, x.PropModeReplace, &hints, len(hints))
}

@(private = "file")
read_atoms :: proc(n: ^X11_Window, window: x.Window, property: x.Atom) -> []x.Atom {
	data: [^]u8
	kind: x.Atom
	format: i32
	items, left: uint
	if x.GetWindowProperty(n.display, window, property, 0, 1024, false, x.XA_ATOM, &kind, &format, &items, &left, &data) != 0 || data == nil do return nil
	if format != 32 {
		x.Free(data)
		return nil
	}
	return (cast([^]x.Atom)data)[:items]
}

// The window manager says what state it has put the window in, and what it allows.
x11_frame_property :: proc(win: ^Window, atom: x.Atom) {
	n := &win.native.x11
	a := &n.frame.atoms
	if !win.frame.on || atom != a[.State] && atom != a[.Actions] do return
	list := read_atoms(n, n.window, atom)
	defer x.Free(raw_data(list))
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
tell_window_manager :: proc(n: ^X11_Window, message: x.Atom, data: [5]int) {
	event: x.XEvent
	event.xclient = {type = .ClientMessage, display = n.display, window = n.window, message_type = message, format = 32}
	event.xclient.data.l = data
	x.SendEvent(n.display, n.root, false, {.SubstructureNotify, .SubstructureRedirect}, &event)
	x.Flush(n.display)
}

@(private = "file")
move_or_resize :: proc(win: ^Window, edges: Edges, left, top: i32) {
	n := &win.native.x11
	direction := 8 // Move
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
	// The window manager can only follow the pointer once we have let go of it.
	x.UngrabPointer(n.display, x.CurrentTime)
	tell_window_manager(n, n.frame.atoms[.Move_Resize], {int(left), int(top), direction, 1, 1})
}

// True if the event was for the frame alone.
x11_frame_pointer :: proc(win: ^Window, e: ^x.XEvent) -> bool {
	i, f, n := win.input, &win.frame, &win.native.x11
	if !f.on do return false
	m := &e.xmotion // Shares its coordinates with the button events
	#partial switch e.type {
	case .LeaveNotify:
		f.edges = {}
	case .MotionNotify:
		from := f.press
		if drags_bar(win, i.mouse_x, i.mouse_y) {
			// The release goes to the window manager. Start where the press was.
			button_event(win, .Left, false, false)
			scale := pixel_scale(win)
			move_or_resize(win, {}, m.x_root - i32((i.mouse_x - from.x) * scale), m.y_root - i32((i.mouse_y - from.y) * scale))
			return true
		}
		edges := i.mouse_down ? {} : frame_edges(win, i.mouse_x, i.mouse_y, EDGE_INSIDE)
		if edges != f.edges {
			f.edges = edges
			apply_x11_cursor(win)
		}
		if edges != {} do i.mouse_inside = false
	case .ButtonRelease:
		if e.xbutton.button == .Button1 do f.held = false
	case .ButtonPress:
		if e.xbutton.button == .Button1 {
			if edges := frame_edges(win, i.mouse_x, i.mouse_y, EDGE_INSIDE); edges != {} {
				move_or_resize(win, edges, m.x_root, m.y_root)
				return true
			}
		}
		if frame_part(win, i.mouse_x, i.mouse_y) != .Bar do return false
		#partial switch e.xbutton.button {
		case .Button1:
			if press_bar(win, i.mouse_x, i.mouse_y, u32(e.xbutton.time), 0) && .Maximize in f.offered do _set_maximized(win, !f.maximized)
		case .Button3:
			if !n.frame.menu do return false
			x.UngrabPointer(n.display, x.CurrentTime)
			tell_window_manager(n, n.frame.atoms[.Show_Menu], {0, int(m.x_root), int(m.y_root), 0, 0})
			return true
		}
	}
	return false
}

_minimize :: proc(win: ^Window) {
	n := &win.native
	if d := n.x11.display; d != nil {
		x.IconifyWindow(d, n.x11.window, x.DefaultScreen(d))
		x.Flush(d)
		return
	}
	wl_send_words(&n.wire, n.xdg_toplevel_id, XDG_TOPLEVEL_REQ_SET_MINIMIZED, nil)
	wl_wire_flush(&n.wire)
}

_set_maximized :: proc(win: ^Window, on: bool) {
	n := &win.native
	if n.x11.display != nil {
		a := &n.x11.frame.atoms
		tell_window_manager(&n.x11, a[.State], {int(on), int(a[.Vertical]), int(a[.Horizontal]), 1, 0})
		return
	}
	wl_send_words(&n.wire, n.xdg_toplevel_id, on ? XDG_TOPLEVEL_REQ_SET_MAXIMIZED : XDG_TOPLEVEL_REQ_UNSET_MAXIMIZED, nil)
	wl_wire_flush(&n.wire)
}
