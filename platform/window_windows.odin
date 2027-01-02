package platform

import "../headless"

import "base:runtime"
import "core:sync"
import w "core:sys/windows"
import "core:unicode/utf16"

_VULKAN_LOADER_LIB   :: "vulkan-1.dll"
_VULKAN_SOFTWARE_LIB :: "vk_swiftshader.dll" // Ship SwiftShader beside the program

foreign import user32 "system:User32.lib"
foreign user32 {
	GetPointerType :: proc(id: u32, kind: ^w.POINTER_INPUT_TYPE) -> w.BOOL ---
	MsgWaitForMultipleObjectsEx :: proc(count: u32, handles: [^]w.HANDLE, ms, mask, flags: u32) -> u32 ---
	VkKeyScanW                  :: proc(character: u16) -> i16 ---
}

Native_Window :: struct {
	hwnd:           w.HWND,
	placement:      w.WINDOWPLACEMENT,
	windowed_style: w.LONG_PTR,
	surrogate:      rune,
	instance:       w.HINSTANCE,
	pixels:         [2]u32,
	wake:           u32,
	minimized:      bool,
	outputs:        [dynamic]Display,
	marquee:        Marquee_Output,
	notice:         Notice,
	pads:           ^Gamepads,
	call:           Window_Call,
	tracking:       Tracking,
	access:         ^Automation,
}

// Kept beside the window, so that no other program's message can name one.
Window_Call :: struct {
	job:  proc(data: rawptr) -> bool,
	data: rawptr,
}

RUN_CALL :: w.WM_APP + 1

read_appearance :: proc(win: ^Window) {
	value: u32
	size := u32(size_of(value))
	status := w.RegGetValueW(
		w.HKEY_CURRENT_USER,
		w.L(
			"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
		),
		w.L("AppsUseLightTheme"),
		w.RRF_RT_REG_DWORD,
		nil,
		&value,
		&size,
	)
	if status == 0 {
		win.appearance.scheme = value == 0 ? .Dark : .Light
	}
}

client_size :: proc(win: ^Window) {
	rect: w.RECT
	if !w.GetClientRect(win.native.hwnd, &rect) || rect.right <= 0 || rect.bottom <= 0 do return
	dpi := max(1, w.GetDpiForWindow(win.native.hwnd))
	win.scale = (dpi * SCALE_UNIT + 48) / 96
	win.native.pixels = {u32(rect.right), u32(rect.bottom)}
	win.width = max(
		1,
		(u32(rect.right) * SCALE_UNIT + win.scale / 2) /
		win.scale,
	)
	win.height = max(
		1,
		(u32(rect.bottom) * SCALE_UNIT + win.scale / 2) /
		win.scale,
	)
	resized(win)
}

_output_size :: proc(win: ^Window) -> (width, height: int) {
	hwnd: w.HWND
	if win != nil do hwnd = win.native.hwnd
	monitor := w.MonitorFromWindow(
		hwnd,
		.MONITOR_DEFAULTTONEAREST,
	)
	info := w.MONITORINFO {
		cbSize = size_of(w.MONITORINFO),
	}
	if w.GetMonitorInfoW(monitor, &info) {
		r := info.rcMonitor
		return int(r.right - r.left), int(r.bottom - r.top)
	}
	return
}

_letter_key :: proc(_: ^Window, letter: rune) -> (place: u8, known: bool) {
	key := VkKeyScanW(u16(letter))
	if key == -1 do return 0, true
	return u8(w.MapVirtualKeyW(u32(key & 0xff), w.MAPVK_VK_TO_VSC)), true
}

virtual_key :: proc(key: w.WPARAM) -> headless.Key {
	if key >= w.VK_F1 && key <= w.VK_F24 do return headless.Key(int(headless.Key.F1) + int(key - w.VK_F1))
	switch key {
	case w.VK_ESCAPE:
		return .Escape
	case w.VK_RETURN:
		return .Enter
	case w.VK_SPACE:
		return .Space
	case w.VK_BACK:
		return .Backspace
	case w.VK_DELETE:
		return .Delete
	case w.VK_TAB:
		return .Tab
	case w.VK_UP:
		return .Up
	case w.VK_DOWN:
		return .Down
	case w.VK_LEFT:
		return .Left
	case w.VK_RIGHT:
		return .Right
	case w.VK_HOME:
		return .Home
	case w.VK_END:
		return .End
	case w.VK_PRIOR:
		return .Page_Up
	case w.VK_NEXT:
		return .Page_Down
	case w.VK_SHIFT:
		return .Shift
	case w.VK_CONTROL:
		return .Ctrl
	case w.VK_MENU:
		return .Alt
	case w.VK_LWIN, w.VK_RWIN:
		return .Command
	case w.VK_INSERT:
		return .Insert
	case w.VK_OEM_MINUS, w.VK_SUBTRACT:
		return .Minus
	case w.VK_OEM_PLUS, w.VK_ADD:
		return .Plus
	case w.VK_OEM_COMMA:
		return .Comma
	case w.VK_OEM_PERIOD:
		return .Period
	case w.VK_OEM_1:
		return .Semicolon
	case w.VK_OEM_2:
		return .Slash
	case w.VK_OEM_3:
		return .Grave
	case w.VK_OEM_4:
		return .Bracket_Left
	case w.VK_OEM_5:
		return .Backslash
	case w.VK_OEM_6:
		return .Bracket_Right
	case w.VK_OEM_7:
		return .Quote
	}
	if key >= '0' && key <= '9' || key >= 'A' && key <= 'Z' do return character_key(rune(key))
	return .None
}

window_proc :: proc "system" (
	hwnd: w.HWND,
	msg: u32,
	wp: w.WPARAM,
	lp: w.LPARAM,
) -> w.LRESULT {
	context = runtime.default_context()
	win := (^Window)(
		uintptr(w.GetWindowLongPtrW(hwnd, w.GWLP_USERDATA)),
	)
	if msg == w.WM_NCCREATE {
		create := (^w.CREATESTRUCTW)(uintptr(lp))
		win = (^Window)(create.lpCreateParams)
		win.native.hwnd = hwnd
		w.SetWindowLongPtrW(
			hwnd,
			w.GWLP_USERDATA,
			w.LONG_PTR(uintptr(win)),
		)
	}
	if win == nil do return w.DefWindowProcW(hwnd, msg, wp, lp)

	input := win.input
	if win.frame.on && !win.fullscreen {
		switch msg {
		case w.WM_NCCALCSIZE:
			return own_frame_size(win, wp, lp)
		case w.WM_NCHITTEST:
			return own_frame_hit(win, wp, lp)
		case w.WM_NCMOUSEMOVE, w.WM_NCLBUTTONDOWN, w.WM_NCLBUTTONDBLCLK, w.WM_NCLBUTTONUP, w.WM_NCRBUTTONUP:
			if own_frame_pointer(win, msg, wp, lp) do return 0
		}
	}
	switch msg {
	case w.WM_GETOBJECT:
		if i32(lp) == -25 do return automation_root(win, wp, lp)
	case w.WM_INPUT, w.WM_INPUT_DEVICE_CHANGE:
		if win.native.pads != nil {
			read_hid_pad(win.native.pads, msg, wp, lp)
		}
	// WM_INPUT cleanup belongs to DefWindowProc.
	case w.WM_CLOSE:
		close_request(win)
		return 0
	case w.WM_NCDESTROY:
		w.SetWindowLongPtrW(hwnd, w.GWLP_USERDATA, 0)
	case w.WM_APP:
		if wp != 0 || win.redraw_on_wake do win.needs_redraw = true
		sync.atomic_store(&win.native.wake, 0)
		return 0
	case RUN_CALL:
		call := win.native.call
		win.native.call = {}
		return call.job != nil && call.job(call.data) ? 1 : 0
	case w.WM_PAINT:
		w.ValidateRect(hwnd, nil)
		win.needs_redraw = true
		return 0
	case w.WM_ERASEBKGND:
		return 1
	case w.WM_SETFOCUS, w.WM_KILLFOCUS:
		keyboard_focus(win, msg == w.WM_SETFOCUS)
		if input != nil {
			input.ctrl_down =
				win.focused && w.GetKeyState(w.VK_CONTROL) < 0
			input.shift_down =
				win.focused && w.GetKeyState(w.VK_SHIFT) < 0
			if !win.focused do win.native.surrogate = 0
		}
		win.needs_redraw = true
	case w.WM_SIZE:
		win.native.minimized = wp == w.SIZE_MINIMIZED
		if !win.native.minimized {
			win.frame.maximized = wp == w.SIZE_MAXIMIZED
			client_size(win)
		}
		// Draw this size before the edge moves on.
		yield_to_program()
		return 0
	case w.WM_ENTERSIZEMOVE, w.WM_ENTERMENULOOP:
		w.SetTimer(hwnd, LOOP_TIMER, w.USER_TIMER_MINIMUM, nil)
	case w.WM_EXITSIZEMOVE, w.WM_EXITMENULOOP:
		w.KillTimer(hwnd, LOOP_TIMER)
	case w.WM_TIMER:
		if wp == LOOP_TIMER {
			yield_to_program()
			return 0
		}
	case w.WM_DPICHANGED:
		r := (^w.RECT)(uintptr(lp))
		w.SetWindowPos(
			hwnd,
			nil,
			r.left,
			r.top,
			r.right - r.left,
			r.bottom - r.top,
			w.SWP_NOZORDER | w.SWP_NOACTIVATE,
		)
		client_size(win)
		return 0
	case w.WM_DISPLAYCHANGE:
		refresh_displays(win)
		win.needs_redraw = true
	case w.WM_MOVE:
		win.needs_redraw = true
	case w.WM_SETTINGCHANGE, w.WM_THEMECHANGED:
		read_appearance(win)
		win.needs_redraw = true
	case w.WM_POINTERCAPTURECHANGED:
		if win.touch.active && win.touch.id == u32(u16(wp)) {
			cancel_touch(win)
			return 0
		}
	case w.WM_POINTERDOWN, w.WM_POINTERUPDATE, w.WM_POINTERUP:
		id := u32(u16(wp))
		kind: w.POINTER_INPUT_TYPE
		if !GetPointerType(id, &kind) || kind != .PT_TOUCH do break
		flags := u16(wp >> 16)
		if flags & 0x2000 == 0 do return 0 // POINTER_MESSAGE_FLAG_PRIMARY
		if flags & 0x8000 != 0 { // POINTER_MESSAGE_FLAG_CANCELED
			cancel_touch(win)
			return 0
		}
		at := w.POINT{i32(i16(u16(lp))), i32(i16(u16(lp >> 16)))}
		if !w.ScreenToClient(hwnd, &at) {
			cancel_touch(win)
			return 0
		}
		point := [2]f32{f32(at.x), f32(at.y)} / pixel_scale(win)
		if msg == w.WM_POINTERDOWN {
			begin_touch(win, id, point)
		} else {
			move_touch(win, id, point)
			if msg == w.WM_POINTERUP do end_touch(win, id)
		}
		// Returning here also stops DefWindowProc promoting this tap to a click.
		return 0
	case w.WM_MOUSEMOVE,
	     w.WM_LBUTTONDOWN,
	     w.WM_LBUTTONUP,
	     w.WM_RBUTTONDOWN,
	     w.WM_RBUTTONUP,
	     w.WM_MBUTTONDOWN,
	     w.WM_MBUTTONUP:
		if input == nil do return 0
		scale := pixel_scale(win)
		x := f32(i16(u16(lp))) / scale
		y := f32(i16(u16(lp >> 16))) / scale
		input.mouse_x, input.mouse_y = x, y
		track_pointer(win, .Content)
		input.mouse_inside = true
		ctrl := wp & w.MK_CONTROL != 0
		switch msg {
		case w.WM_LBUTTONDOWN:
			w.SetCapture(hwnd)
			button_event(win, .Left, true, ctrl)
		case w.WM_LBUTTONUP:
			button_event(win, .Left, false, ctrl)
			w.ReleaseCapture()
		case w.WM_RBUTTONDOWN, w.WM_RBUTTONUP:
			button_event(
				win,
				.Right,
				msg == w.WM_RBUTTONDOWN,
				ctrl,
			)
		case w.WM_MBUTTONDOWN, w.WM_MBUTTONUP:
			button_event(
				win,
				.Middle,
				msg == w.WM_MBUTTONDOWN,
				ctrl,
			)
		case:
			motion_event(win)
		}
		return 0
	case w.WM_SETCURSOR:
		if u16(lp & 0xffff) == w.HTCLIENT {
			w.SetCursor(win_cursor_handle(win.cursor))
			return 1
		}
	case w.WM_MOUSELEAVE, w.WM_NCMOUSELEAVE:
		// Crossing between the bar and the content isn't leaving.
		if win.native.tracking != (msg == w.WM_MOUSELEAVE ? Tracking.Content : .Frame) do break
		win.native.tracking = .None
		if input != nil {
			input.mouse_inside = false
			if msg == w.WM_NCMOUSELEAVE do input.mouse_down = false
		}
		win.needs_redraw = true
	case w.WM_CAPTURECHANGED:
		if input != nil && input.mouse_down do button_event(win, .Left, false, false)
	case w.WM_MOUSEWHEEL, w.WM_MOUSEHWHEEL:
		if input != nil {
			delta := i16(u16(wp >> 16))
			units := f32(delta) * 10 / w.WHEEL_DELTA
			if msg == w.WM_MOUSEHWHEEL do scroll_event(win, {units, 0})
			else do scroll_event(win, {0, -units})
			input.direct_scroll =
				abs(i32(delta)) < w.WHEEL_DELTA
			input.ctrl_down = wp & w.MK_CONTROL != 0
			input.shift_down = wp & w.MK_SHIFT != 0
			win.needs_redraw = true
		}
		return 0
	case w.WM_DROPFILES:
		drop_files(win, w.HDROP(uintptr(wp)))
		return 0
	case w.WM_IME_COMPOSITION:
		ime_preedit(win, lp)
	case w.WM_IME_ENDCOMPOSITION:
		if win.listener != nil {
			win.listener(win, Composition{""})
			win.needs_redraw = true
		}
	case w.WM_UNICHAR:
		if wp == 0xffff do return 1
		commit_rune(win, rune(wp))
		return 0
	case w.WM_CHAR:
		ch := rune(wp)
		if ch >= 0xd800 && ch <= 0xdbff {
			win.native.surrogate = ch
			return 0
		}
		if high := win.native.surrogate; high != 0 {
			win.native.surrogate = 0
			ch = utf16.decode_surrogate_pair(high, ch)
		}
		for _ in 0 ..< max(1, int(u16(lp))) do commit_rune(win, ch)
		return 0
	case w.WM_KEYDOWN,
	     w.WM_KEYUP,
	     w.WM_SYSKEYDOWN,
	     w.WM_SYSKEYUP:
		if input == nil do break
		input.ctrl_down = w.GetKeyState(w.VK_CONTROL) < 0
		input.shift_down = w.GetKeyState(w.VK_SHIFT) < 0
		input.alt_down = w.GetKeyState(w.VK_MENU) < 0
		down := msg == w.WM_KEYDOWN || msg == w.WM_SYSKEYDOWN
		key_event(
			win,
			virtual_key(wp),
			down,
			down && lp & (1 << 30) != 0,
		)
		if msg == w.WM_SYSKEYUP || msg == w.WM_SYSKEYDOWN do break
		if !down do return 0
		if input.ctrl_down {
			switch wp {
			case w.VK_OEM_PLUS, w.VK_ADD:
				input.zoom_steps += 1
			case w.VK_OEM_MINUS, w.VK_SUBTRACT:
				input.zoom_steps -= 1
			case '0', w.VK_NUMPAD0:
				input.zoom_reset, input.zoom_steps = true, 0
			}
		}
		return 0
	}
	return w.DefWindowProcW(hwnd, msg, wp, lp)
}

_open_window :: proc(
	win: ^Window,
	title, app_id: cstring,
	width, height: u32,
	own_frame: bool,
) -> Window_Error {
	win.frame = {on = own_frame, offered = {.Minimize, .Maximize, .Close}}
	w.SetProcessDpiAwarenessContext(
		w.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
	)
	win.native.instance = w.HINSTANCE(w.GetModuleHandleW(nil))
	class := w.WNDCLASSEXW {
		cbSize        = size_of(w.WNDCLASSEXW),
		lpfnWndProc   = window_proc,
		hInstance     = win.native.instance,
		hCursor       = w.LoadCursorA(nil, w.IDC_ARROW),
		lpszClassName = w.utf8_to_wstring(string(app_id)),
	}
	if w.RegisterClassExW(&class) == 0 &&
	   !w.GetClassInfoExW(
			   class.hInstance,
			   class.lpszClassName,
			   &class,
		   ) {
		return .Surface_Failed
	}
	style := w.WS_OVERLAPPEDWINDOW
	hwnd := w.CreateWindowExW(
		0,
		class.lpszClassName,
		w.utf8_to_wstring(string(title)),
		style,
		w.CW_USEDEFAULT,
		w.CW_USEDEFAULT,
		w.CW_USEDEFAULT,
		w.CW_USEDEFAULT,
		nil,
		nil,
		class.hInstance,
		win,
	)
	if hwnd == nil do return .Surface_Failed

	// Windows picks the display and cascade offset. Fit the whole frame,
	// including that offset and this display's title bar, before the first show.
	work := w.MONITORINFO {
		cbSize = size_of(w.MONITORINFO),
	}
	position: w.RECT
	if w.GetWindowRect(hwnd, &position) &&
	   w.GetMonitorInfoW(
		   w.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST),
		   &work,
	   ) {
		dpi := w.GetDpiForWindow(hwnd)
		frame := w.RECT {
			right  = i32(width * dpi / 96),
			bottom = i32(height * dpi / 96),
		}
		outer_rect(win, &frame, style)
		area := work.rcWork
		cx := min(
			frame.right - frame.left,
			area.right - area.left,
		)
		cy := min(
			frame.bottom - frame.top,
			area.bottom - area.top,
		)
		x := clamp(position.left, area.left, area.right - cx)
		y := clamp(position.top, area.top, area.bottom - cy)
		w.SetWindowPos(
			hwnd,
			nil,
			x,
			y,
			cx,
			cy,
			// The frame is only asked about again if we say that it changed.
			w.SWP_NOZORDER | w.SWP_NOACTIVATE | w.SWP_FRAMECHANGED,
		)
	}
	read_appearance(win)
	refresh_displays(win)
	client_size(win)
	w.ShowWindow(hwnd, w.SW_SHOW)
	return .None
}

_close_window :: proc(win: ^Window) {
	stop_marquee(win)
	hide_notice(win)
	release_marquee(&win.native)
	delete(win.native.outputs)
	close_automation(win)
	if win.native.hwnd != nil do w.DestroyWindow(win.native.hwnd)
	win.native = {}
}

_wake_window :: proc(win: ^Window) {
	if win == nil || win.native.hwnd == nil do return
	if sync.atomic_exchange(&win.native.wake, 1) == 0 &&
	   !w.PostMessageW(win.native.hwnd, w.WM_APP, 0, 0) {
		sync.atomic_store(&win.native.wake, 0)
	}
}

_run_on_window :: proc(win: ^Window, data: rawptr, job: proc(data: rawptr) -> bool) -> bool {
	win.native.call = {job, data}
	return w.SendMessageW(win.native.hwnd, RUN_CALL, 0, 0) != 0
}

_poll_events :: proc(win: ^Window) -> bool {
	return dispatch_messages({win}, 0)
}

// A FIFO swapchain paces animation. Do not block waiting for a message
// when the last frame requested another one.
_wait_events :: proc(win: ^Window, timeout_ms: i32) -> bool {
	timeout := timeout_ms
	if win.should_close || (win.needs_redraw && !win.native.minimized) do timeout = 0
	return dispatch_messages({win}, timeout)
}

dispatch_messages :: proc(
	windows: []^Window,
	timeout_ms: i32,
) -> bool {
	// Windows still has to finish the message that this frame was drawn in.
	if timeout_ms != 0 && !pump.inside {
		MWMO_INPUTAVAILABLE :: 4
		if MsgWaitForMultipleObjectsEx(0, nil, u32(timeout_ms), w.QS_ALLINPUT, MWMO_INPUTAVAILABLE) == w.WAIT_FAILED do return false
	}
	if drain_messages() do for win in windows do win.should_close = true
	return true
}
