#+private
package platform

import "../headless"
import w "core:sys/windows"

foreign import shell32 "system:Shell32.lib"
foreign shell32 {
	SHAppBarMessage :: proc "system" (msg: w.DWORD, data: ^App_Bar_Data) -> uintptr ---
}

App_Bar_Data :: struct {
	size:     w.DWORD,
	hwnd:     w.HWND,
	callback: w.UINT,
	edge:     w.UINT,
	rect:     w.RECT,
	param:    w.LPARAM,
}

Title_Bar_Info :: struct {
	size:   w.DWORD,
	bar:    w.RECT,
	states: [6]w.DWORD,
	rects:  [6]w.RECT,
}

// Which of the two kinds of leave message Windows owes us
Tracking :: enum u8 {
	None,
	Content,
	Frame,
}

// The keyboard and screen readers find the window's menu and buttons through the
// ordinary style. So do snapping, the shadow and the animations. Only the part of
// the frame that holds the title bar goes.
own_frame_size :: proc(win: ^Window, wp: w.WPARAM, lp: w.LPARAM) -> w.LRESULT {
	hwnd := win.native.hwnd
	if wp == 0 do return w.DefWindowProcW(hwnd, w.WM_NCCALCSIZE, wp, lp)
	client := (^w.RECT)(uintptr(lp))
	top := client.top
	if result := w.DefWindowProcW(hwnd, w.WM_NCCALCSIZE, wp, lp); result != 0 do return result
	client.top = top
	if !w.IsZoomed(hwnd) do return 0
	// A maximised window hangs over the screen by the width of its edges.
	client.top += edge_height(hwnd)
	// It also has to leave a taskbar that hides itself something to point at.
	screen := w.MONITORINFO{cbSize = size_of(w.MONITORINFO)}
	if !w.GetMonitorInfoW(w.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST), &screen) do return 0
	ABM_GETSTATE, ABM_GETAUTOHIDEBAREX, ABS_AUTOHIDE :: 4, 11, 1
	data := App_Bar_Data{size = size_of(App_Bar_Data)}
	if SHAppBarMessage(ABM_GETSTATE, &data) & ABS_AUTOHIDE == 0 do return 0
	GAP :: 2
	for edge in u32(0) ..= 3 {
		data = {size = size_of(App_Bar_Data), edge = edge, rect = screen.rcMonitor}
		if SHAppBarMessage(ABM_GETAUTOHIDEBAREX, &data) == 0 do continue
		switch edge {
		case 0: client.left += GAP
		case 1: client.top += GAP
		case 2: client.right -= GAP
		case 3: client.bottom -= GAP
		}
	}
	return 0
}

edge_height :: proc(hwnd: w.HWND) -> i32 {
	dpi := w.GetDpiForWindow(hwnd)
	return w.GetSystemMetricsForDpi(w.SM_CXPADDEDBORDER, dpi) + w.GetSystemMetricsForDpi(w.SM_CYSIZEFRAME, dpi)
}

// The whole window for a client area of this size
outer_rect :: proc(win: ^Window, rect: ^w.RECT, style: u32) {
	top := rect.top
	w.AdjustWindowRectExForDpi(rect, style, false, 0, w.GetDpiForWindow(win.native.hwnd))
	if win.frame.on do rect.top = top
}

// A point on the screen in the window's logical units
frame_point :: proc(win: ^Window, lp: w.LPARAM) -> (x, y: f32) {
	at := w.POINT{i32(i16(u16(lp))), i32(i16(u16(lp >> 16)))}
	w.ScreenToClient(win.native.hwnd, &at)
	scale := pixel_scale(win)
	return f32(at.x) / scale, f32(at.y) / scale
}

own_frame_hit :: proc(win: ^Window, wp: w.WPARAM, lp: w.LPARAM) -> w.LRESULT {
	hwnd := win.native.hwnd
	hit := w.DefWindowProcW(hwnd, w.WM_NCHITTEST, wp, lp)
	if hit != w.HTCLIENT || !frame_visible(win) do return hit
	x, y := frame_point(win, lp)
	part := frame_part(win, x, y)
	// Windows 11 offers its snap layouts over whatever answers as the maximise button.
	#partial switch part {
	case .Minimize: return w.HTMINBUTTON
	case .Maximize: return w.HTMAXBUTTON
	case .Close:    return w.HTCLOSE
	}
	if !win.frame.maximized && win.fixed_size == {} && y * pixel_scale(win) < f32(edge_height(hwnd)) {
		if x < CORNER do return w.HTTOPLEFT
		if x >= f32(win.width) - CORNER do return w.HTTOPRIGHT
		return w.HTTOP
	}
	return part == .Bar ? w.HTCAPTION : w.HTCLIENT
}

track_pointer :: proc(win: ^Window, kind: Tracking) {
	if win.native.tracking == kind do return
	track := w.TRACKMOUSEEVENT {
		cbSize    = size_of(w.TRACKMOUSEEVENT),
		dwFlags   = w.TME_LEAVE | (kind == .Frame ? w.TME_NONCLIENT : 0),
		hwndTrack = win.native.hwnd,
	}
	w.TrackMouseEvent(&track)
	win.native.tracking = kind
}

// Windows sends its own messages over the bar and the buttons. Pass the pointer on,
// so that the program draws and answers them like everything else it shows.
own_frame_pointer :: proc(win: ^Window, msg: u32, wp: w.WPARAM, lp: w.LPARAM) -> (handled: bool) {
	input := win.input
	if input == nil || !frame_visible(win) do return false
	button := wp == w.HTMINBUTTON || wp == w.HTMAXBUTTON || wp == w.HTCLOSE
	input.mouse_x, input.mouse_y = frame_point(win, lp)
	switch msg {
	case w.WM_NCMOUSEMOVE:
		track_pointer(win, .Frame)
		input.mouse_inside = true
		motion_event(win)
	case w.WM_NCLBUTTONDOWN, w.WM_NCLBUTTONDBLCLK:
		if button {
			button_event(win, .Left, true, false)
			return true
		}
		if wp == w.HTCAPTION && msg == w.WM_NCLBUTTONDOWN {
			// Lets an open menu close
			button_event(win, .Left, true, false)
			button_event(win, .Left, false, false)
		}
	case w.WM_NCLBUTTONUP:
		if input.mouse_down do button_event(win, .Left, false, false)
		return button
	case w.WM_NCRBUTTONUP:
		if wp != w.HTCAPTION do return false
		window_menu(win, i32(i16(u16(lp))), i32(i16(u16(lp >> 16))))
		return true
	}
	return false
}

window_menu :: proc(win: ^Window, x, y: i32) {
	hwnd := win.native.hwnd
	menu := w.GetSystemMenu(hwnd, false)
	if menu == nil do return
	big, fixed := win.frame.maximized, win.fixed_size != {}
	enable :: proc(menu: w.HMENU, item: u32, on: bool) {
		w.EnableMenuItem(menu, item, w.MF_BYCOMMAND | (on ? w.MF_ENABLED : w.MF_GRAYED))
	}
	enable(menu, w.SC_RESTORE, big)
	enable(menu, w.SC_MOVE, !big)
	enable(menu, w.SC_SIZE, !big && !fixed)
	enable(menu, w.SC_MINIMIZE, true)
	enable(menu, w.SC_MAXIMIZE, !big && !fixed)
	enable(menu, w.SC_CLOSE, true)
	SetMenuDefaultItem(menu, w.SC_CLOSE, 0)
	command := w.TrackPopupMenu(menu, w.TPM_RETURNCMD | w.TPM_RIGHTBUTTON, x, y, 0, hwnd, nil)
	if command != 0 do w.PostMessageW(hwnd, w.WM_SYSCOMMAND, w.WPARAM(uint(command)), 0)
}

foreign import frame_user32 "system:User32.lib"
foreign frame_user32 {
	SetMenuDefaultItem :: proc "system" (menu: w.HMENU, item, by_position: u32) -> w.BOOL ---
}

// Screen readers ask where the title bar and its buttons are.
WM_GETTITLEBARINFOEX :: 0x033F
title_bar_info :: proc(win: ^Window, info: ^Title_Bar_Info) {
	screen :: proc(win: ^Window, r: headless.Rect) -> w.RECT {
		scale := pixel_scale(win)
		a := w.POINT{i32(r.x * scale), i32(r.y * scale)}
		b := w.POINT{i32((r.x + r.w) * scale), i32((r.y + r.h) * scale)}
		w.ClientToScreen(win.native.hwnd, &a)
		w.ClientToScreen(win.native.hwnd, &b)
		return {a.x, a.y, b.x, b.y}
	}
	FOCUSABLE, INVISIBLE :: 0x0010_0000, 0x8000
	f := &win.frame
	info.states, info.rects = INVISIBLE, {}
	info.bar = screen(win, {0, 0, f32(win.width), f.bar})
	info.states[0], info.rects[0] = FOCUSABLE, info.bar
	for slot, button in ([Window_Button]int{.Minimize = 2, .Maximize = 3, .Close = 5}) {
		if button not_in f.offered do continue
		info.states[slot], info.rects[slot] = 0, screen(win, f.buttons[button])
	}
}

_minimize :: proc(win: ^Window) {
	w.ShowWindow(win.native.hwnd, w.SW_MINIMIZE)
}

_set_maximized :: proc(win: ^Window, on: bool) {
	w.ShowWindow(win.native.hwnd, on ? w.SW_MAXIMIZE : w.SW_RESTORE)
}
