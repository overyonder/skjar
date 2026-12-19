#+build linux
#+private
package platform

import "../headless"

import "core:strconv"
import "core:sys/linux"
import x "vendor:x11/xlib"

// The vendor binding supplies XRRGetMonitors and XrmGetStringDatabase
// but lacks the matching destructors and RandR version/event calls.
foreign import randr "system:Xrandr"
foreign randr {
	XRRQueryVersion :: proc(d: ^x.Display, major, minor: ^i32) -> b32 ---
	XRRSelectInput  :: proc(d: ^x.Display, root: x.Window, mask: i32) ---
	XRRFreeMonitors :: proc(monitors: [^]x.XRRMonitorInfo) ---
}

foreign import libx11 "system:X11"
foreign libx11 {
	XrmDestroyDatabase :: proc(database: x.XrmDatabase) ---
}

X11_Window :: struct {
	display:              ^x.Display,
	root, window:         x.Window,
	protocols, delete_wm: x.Atom,
	resources:            x.Atom,
	randr_event:          i32,
	output:               u32,
	can_show_marquee:     bool,
	marquee:              X11_Marquee,
}

connect_x11 :: proc(win: ^Window) -> Window_Error {
	// Vulkan may access this connection from a driver thread.
	if !x.InitThreads() do return .Connect_Failed
	d := x.OpenDisplay(nil)
	if d == nil do return .Connect_Failed
	n := &win.native.x11
	n.display, n.root = d, x.DefaultRootWindow(d)
	opcode, base, err, major, minor: i32
	if x.QueryExtension(d, "RANDR", &opcode, &base, &err) &&
	   XRRQueryVersion(d, &major, &minor) &&
	   (major > 1 || major == 1 && minor >= 5) {
		n.randr_event = base
		// Screen, CRTC and output changes.
		XRRSelectInput(d, n.root, 1 | 2 | 4)
	}
	x11_outputs(win)
	return .None
}

open_x11 :: proc(
	win: ^Window,
	title, app_id: cstring,
) -> Window_Error {
	n := &win.native.x11
	d := n.display
	n.protocols = x.InternAtom(d, "WM_PROTOCOLS", false)
	n.delete_wm = x.InternAtom(d, "WM_DELETE_WINDOW", false)
	n.resources = x.InternAtom(d, "RESOURCE_MANAGER", false)
	x.SelectInput(d, n.root, {.PropertyChange})
	x.XrmInitialize()
	n.can_show_marquee =
		n.randr_event != 0 && x11_marquee_supported(d)
	win.scale = x11_scale(n)
	w, h := buffer_size(win)
	mw, mh := x11_output_size(win)
	if mw > 0 do w = min(w, u32(max(1, mw - 32)))
	if mh > 0 do h = min(h, u32(max(1, mh - 80)))
	n.window = x.CreateSimpleWindow(
		d,
		n.root,
		0,
		0,
		w,
		h,
		0,
		0,
		0,
	)
	if n.window == 0 do return .Surface_Failed
	x.StoreName(d, n.window, title)
	class := x.XClassHint {
		res_name  = app_id,
		res_class = app_id,
	}
	x.SetClassHint(d, n.window, &class)
	pid := uint(linux.getpid())
	x.ChangeProperty(
		d,
		n.window,
		x.InternAtom(d, "_NET_WM_PID", false),
		x.XA_CARDINAL,
		32,
		x.PropModeReplace,
		&pid,
		1,
	)
	if !x.SetWMProtocols(d, n.window, &n.delete_wm, 1) do return .Configure_Failed
	x.SelectInput(
		d,
		n.window,
		{
			.KeyPress,
			.KeyRelease,
			.ButtonPress,
			.ButtonRelease,
			.PointerMotion,
			.EnterWindow,
			.LeaveWindow,
			.FocusChange,
			.Exposure,
			.StructureNotify,
		},
	)
	x.MapWindow(d, n.window)
	// Flush the creation before the Vulkan loader sees this XID.
	attr: x.XWindowAttributes
	if !x.GetWindowAttributes(d, n.window, &attr) do return .Configure_Failed
	x11_configure(win, attr.width, attr.height)
	win.resized, win.needs_redraw = false, true
	return .None
}

close_x11 :: proc(n: ^Native_Window) {
	if n.x11.window != 0 do x.DestroyWindow(n.x11.display, n.x11.window)
	x.CloseDisplay(n.x11.display)
}

// Read the live resource property. XResourceManagerString only returns
// the copy from when the connection opened.
x11_scale :: proc(n: ^X11_Window) -> u32 {
	data: [^]u8
	kind: x.Atom
	format: i32
	items, left: uint
	if x.GetWindowProperty(
		   n.display,
		   n.root,
		   n.resources,
		   0,
		   1 << 18,
		   false,
		   0,
		   &kind,
		   &format,
		   &items,
		   &left,
		   &data,
	   ) !=
		   0 ||
	   data == nil {
		return SCALE_UNIT
	}
	defer x.Free(data)
	if format != 8 || left != 0 do return SCALE_UNIT
	db := x.XrmGetStringDatabase(cast(cstring)data)
	if db == nil do return SCALE_UNIT
	defer XrmDestroyDatabase(db)
	name: cstring
	value: x.XrmValue
	if x.XrmGetResource(
		   db,
		   "Xft.dpi",
		   "Xft.Dpi",
		   &name,
		   &value,
	   ) &&
	   value.addr != nil {
		dpi, ok := strconv.parse_f64(
			string(cast(cstring)value.addr),
		)
		if ok && dpi >= 48 && dpi <= 768 do return u32(dpi * SCALE_UNIT / 96 + 0.5)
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
	if n.randr_event == 0 do return
	count: i32
	monitors := x.XRRGetMonitors(
		n.display,
		n.root,
		true,
		&count,
	)
	if monitors == nil do return
	defer XRRFreeMonitors(monitors)
	for mon in monitors[:count] {
		if mon.width <= 0 || mon.height <= 0 do continue
		out := Scale_Output {
			id     = u32(mon.name),
			x      = mon.x,
			y      = mon.y,
			width  = mon.width,
			height = mon.height,
		}
		if label := x.GetAtomName(n.display, mon.name);
		   label != nil {
			out.length = copy(out.connector[:], string(label))
			x.Free(cast(rawptr)label)
		}
		if mon.primary || n.output == 0 do n.output = out.id
		append(&s.outputs, out)
	}
}

x11_output_size :: proc(win: ^Window) -> (int, int) {
	n := &win.native.x11
	for o in win.native.scaling.outputs {
		if o.id == n.output do return int(o.width), int(o.height)
	}
	screen := x.DefaultScreen(n.display)
	return int(
		x.DisplayWidth(n.display, screen),
	), int(x.DisplayHeight(n.display, screen))
}

x11_configure :: proc(win: ^Window, w, h: i32) {
	if w <= 0 || h <= 0 do return
	n := &win.native.x11
	size := [2]u32{u32(w), u32(h)}
	if win.native.pixels != size {
		win.native.pixels = size
		win.resized, win.needs_redraw = true, true
	}
	win.width = max(
		1,
		(size.x * SCALE_UNIT + win.scale / 2) / win.scale,
	)
	win.height = max(
		1,
		(size.y * SCALE_UNIT + win.scale / 2) / win.scale,
	)
	outputs := win.native.scaling.outputs[:]
	if len(outputs) <= 1 {
		if len(outputs) == 1 do outputs[0].inside = true
		return
	}
	// ConfigureNotify positions may be relative to WM decorations.
	left, top: i32
	child: x.Window
	if !x.TranslateCoordinates(n.display, n.window, n.root, 0, 0, &left, &top, &child) do return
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
	d := win.native.x11.display
	timeout := timeout_ms
	// Xlib or Vulkan can already have read events into the client queue.
	if x.Pending(d) != 0 ||
	   win.should_close ||
	   !win.native.minimized &&
		   (win.needs_redraw || win.resized) {
		timeout = 0
	}
	_, ok := poll_display(
		win,
		linux.Fd(x.ConnectionNumber(d)),
		timeout,
	)
	if !ok do return false
	for _ in 0 ..< x.Pending(d) {
		event: x.XEvent
		x.NextEvent(d, &event)
		x11_event(win, &event)
		if win.should_close do break
	}
	return true
}

x11_event :: proc(win: ^Window, e: ^x.XEvent) {
	n := &win.native.x11
	if n.randr_event != 0 &&
	   (i32(e.type) == n.randr_event ||
			   i32(e.type) == n.randr_event + 1) {
		x11_outputs(win)
		w, h := buffer_size(win)
		x11_configure(win, i32(w), i32(h))
		position_x11_marquee(win)
		win.needs_redraw = true
		return
	}
	if e.type == .MappingNotify {
		x.RefreshKeyboardMapping(&e.xmapping)
		return
	}
	if e.type == .PropertyNotify &&
	   e.xproperty.atom == n.resources {
		if scale := x11_scale(n); scale != win.scale {
			win.scale, win.resized, win.needs_redraw =
				scale, true, true
			w, h := buffer_size(win)
			x11_configure(win, i32(w), i32(h))
		}
		return
	}
	if e.xany.window != n.window do return
	input := win.input
	#partial switch e.type {
	case .ClientMessage:
		msg := &e.xclient
		if msg.message_type == n.protocols &&
		   msg.format == 32 &&
		   x.Atom(msg.data.l[0]) == n.delete_wm {
			win.should_close = true
		}
	case .DestroyNotify:
		n.window, win.should_close = 0, true
	case .MapNotify:
		win.native.minimized, win.needs_redraw = false, true
	case .UnmapNotify:
		win.native.minimized = true
	case .ConfigureNotify:
		x11_configure(
			win,
			e.xconfigure.width,
			e.xconfigure.height,
		)
		position_x11_marquee(win)
		win.needs_redraw = true
	case .Expose:
		win.needs_redraw = true
	case .FocusIn, .FocusOut:
		// A move can return focus to PointerRoot. The pointer still
		// crosses our window, but the gamepad must follow keyboard focus.
		if e.xfocus.detail == .NotifyPointer || e.xfocus.detail == .NotifyInferior do return
		win.focused = e.type == .FocusIn
		if !win.focused && input != nil {
			input.ctrl_down, input.shift_down, input.mouse_down =
				false, false, false
		}
		win.needs_redraw = true
	case .KeyPress, .KeyRelease:
		if e.type == .KeyPress do win.focused = true
		if input != nil do x11_key(input, &e.xkey)
		win.needs_redraw = true
	case .EnterNotify,
	     .LeaveNotify,
	     .MotionNotify,
	     .ButtonPress,
	     .ButtonRelease:
		if input != nil do x11_pointer(win, input, e)
		win.needs_redraw = true
	}
}

x11_pointer :: proc(
	win: ^Window,
	input: ^headless.Input,
	e: ^x.XEvent,
) {
	// Button, crossing and motion events share the XPointer coordinates.
	m := &e.xmotion
	input.mouse_x = f32(m.x) / pixel_scale(win)
	input.mouse_y = f32(m.y) / pixel_scale(win)
	input.mouse_inside =
		e.type != .LeaveNotify &&
		m.x >= 0 &&
		m.y >= 0 &&
		m.x < i32(win.native.pixels.x) &&
		m.y < i32(win.native.pixels.y)
	if e.type != .ButtonPress && e.type != .ButtonRelease do return
	down := e.type == .ButtonPress
	switch e.xbutton.button {
	case .Button1:
		if down && !input.mouse_down {
			input.press_x, input.press_y =
				input.mouse_x, input.mouse_y
			input.press_ctrl = .ControlMask in e.xbutton.state
			input.mouse_pressed = true
		} else if !down && input.mouse_down {
			input.release_x, input.release_y =
				input.mouse_x, input.mouse_y
			input.mouse_released = true
		}
		input.mouse_down = down
	case .Button2:
		return
	case .Button3:
		if down {
			input.context_x, input.context_y =
				input.mouse_x, input.mouse_y
			input.context_pressed = true
		}
	case .Button4, .Button5:
		if down {
			input.ctrl_down = .ControlMask in e.xbutton.state
			input.shift_down = .ShiftMask in e.xbutton.state
			input.scroll_y +=
				-10 if e.xbutton.button == .Button4 else 10
		}
	case:
		// X11 maps a lateral wheel to buttons six and seven.
		id := int(e.xbutton.button)
		if down && (id == 6 || id == 7) do input.scroll_x += id == 6 ? -10 : 10
	}
}

x11_key :: proc(input: ^headless.Input, event: ^x.XKeyEvent) {
	bytes: [32]u8
	sym: x.KeySym
	count := x.LookupString(
		event,
		raw_data(bytes[:]),
		len(bytes),
		&sym,
		nil,
	)
	pressed := event.type == .KeyPress
	input.ctrl_down = .ControlMask in event.state
	input.shift_down = .ShiftMask in event.state
	#partial switch sym {
	case .XK_Control_L, .XK_Control_R:
		input.ctrl_down = pressed
	case .XK_Shift_L, .XK_Shift_R:
		input.shift_down = pressed
	}
	if !pressed do return
	input.key_pressed = true
	#partial switch sym {
	case .XK_Escape:
		push_key(input, .Escape)
	case .XK_Return, .XK_KP_Enter:
		push_key(input, .Enter)
	case .XK_space, .XK_KP_Space:
		push_key(input, .Space)
	case .XK_BackSpace:
		push_key(input, .Backspace)
	case .XK_Delete, .XK_KP_Delete:
		push_key(input, .Delete)
	case .XK_Tab, .XK_KP_Tab, .XK_ISO_Left_Tab:
		push_key(input, .Tab)
	case .XK_Up, .XK_KP_Up:
		push_key(input, .Up)
	case .XK_Down, .XK_KP_Down:
		push_key(input, .Down)
	case .XK_Left, .XK_KP_Left:
		push_key(input, .Left)
	case .XK_Right, .XK_KP_Right:
		push_key(input, .Right)
	case .XK_Home, .XK_KP_Home:
		push_key(input, .Home)
	case .XK_End, .XK_KP_End:
		push_key(input, .End)
	case .XK_Page_Up, .XK_KP_Page_Up:
		push_key(input, .Page_Up)
	case .XK_Page_Down, .XK_KP_Page_Down:
		push_key(input, .Page_Down)
	case .XK_a, .XK_A:
		push_key(input, .A)
	case .XK_f, .XK_F:
		push_key(input, .F)
	case .XK_F5:
		push_key(input, .F5)
	}
	if input.ctrl_down {
		#partial switch sym {
		case .XK_equal, .XK_plus, .XK_KP_Add:
			input.zoom_steps += 1
		case .XK_minus, .XK_KP_Subtract:
			input.zoom_steps -= 1
		case .XK_0, .XK_KP_0:
			input.zoom_reset, input.zoom_steps = true, 0
		}
		return
	}
	for ch in bytes[:count] {
		if ch >= 0x20 &&
		   ch < 0x7f &&
		   int(input.text_len) < len(input.text_buf) {
			input.text_buf[input.text_len] = ch
			input.text_len += 1
		}
	}
}
