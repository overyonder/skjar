#+private
package platform

import "../headless"
import "base:runtime"
import "core:sync"
import w "core:sys/windows"

Native_Dispatcher :: struct {
	thread: w.DWORD,
	wake:   u32,
}

_open_dispatcher :: proc(d: ^Dispatcher) -> bool {
	// Force a thread queue to exist before the first worker can post.
	msg: w.MSG
	w.PeekMessageW(&msg, nil, 0, 0, w.PM_NOREMOVE)
	d.native.thread = w.GetCurrentThreadId()
	return true
}

_close_dispatcher   :: proc(d: ^Dispatcher) {}
_reserve_dispatcher :: proc(d: ^Dispatcher) {}

_wake_dispatcher :: proc(d: ^Dispatcher) {
	if sync.atomic_exchange(&d.native.wake, 1) == 0 &&
	   !w.PostThreadMessageW(d.native.thread, w.WM_NULL, 0, 0) {
		sync.atomic_store(&d.native.wake, 0)
	}
}

_dispatch :: proc(d: ^Dispatcher, timeout_ms: i32) -> bool {
	// PeekMessage drains the thread. The HWND owns its destination sink.
	if sync.atomic_exchange(&d.native.wake, 0) != 0 {
		return dispatch_messages(d.windows[:], 0)
	}
	return dispatch_messages(d.windows[:], timeout_ms)
}

@(private)
win_cursor_handle :: proc(cursor: headless.Cursor) -> w.HCURSOR {
	id: cstring = w.IDC_ARROW
	switch cursor {
	case .Default:
		id = w.IDC_ARROW
	case .Pointer:
		id = w.IDC_HAND
	case .Text:
		id = w.IDC_IBEAM
	case .Resize_EW:
		id = w.IDC_SIZEWE
	case .Resize_NS:
		id = w.IDC_SIZENS
	case .Resize_NWSE:
		id = w.IDC_SIZENWSE
	case .Resize_NESW:
		id = w.IDC_SIZENESW
	case .Move:
		id = w.IDC_SIZEALL
	case .Grab, .Grabbing:
		id = w.IDC_HAND
	case .Not_Allowed:
		id = w.IDC_NO
	}
	return w.LoadCursorA(nil, id)
}

_set_cursor :: proc(win: ^Window) {
	if win.input != nil && win.input.mouse_inside {
		w.SetCursor(win_cursor_handle(win.cursor))
	}
}

_set_title :: proc(win: ^Window) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	w.SetWindowTextW(
		win.native.hwnd,
		w.utf8_to_wstring(string(win.caption)),
	)
}

_fix_size :: proc(win: ^Window) {
	hwnd := win.native.hwnd
	style := w.GetWindowLongPtrW(hwnd, w.GWL_STYLE)
	rect: w.RECT
	if !w.GetClientRect(hwnd, &rect) do return
	style &~= w.LONG_PTR(w.WS_THICKFRAME | w.WS_MAXIMIZEBOX)
	w.SetWindowLongPtrW(hwnd, w.GWL_STYLE, style)
	win.frame.offered -= {.Maximize}
	outer_rect(win, &rect, u32(style))
	w.SetWindowPos(
		hwnd,
		nil,
		0,
		0,
		rect.right - rect.left,
		rect.bottom - rect.top,
		w.SWP_FRAMECHANGED |
		w.SWP_NOMOVE |
		w.SWP_NOZORDER |
		w.SWP_NOACTIVATE,
	)
}

_set_fullscreen :: proc(win: ^Window) {
	n := &win.native
	h := n.hwnd
	flags ::
		w.SWP_FRAMECHANGED | w.SWP_NOZORDER | w.SWP_NOACTIVATE
	if win.fullscreen {
		n.windowed_style = w.GetWindowLongPtrW(h, w.GWL_STYLE)
		n.placement.length = size_of(n.placement)
		monitor := w.MONITORINFO {
			cbSize = size_of(w.MONITORINFO),
		}
		if !w.GetWindowPlacement(h, &n.placement) ||
		   !w.GetMonitorInfoW(
				   w.MonitorFromWindow(
					   h,
					   .MONITOR_DEFAULTTONEAREST,
				   ),
				   &monitor,
			   ) {
			win.fullscreen = false
			return
		}
		area := monitor.rcMonitor
		w.SetWindowLongPtrW(
			h,
			w.GWL_STYLE,
			n.windowed_style &~
			w.LONG_PTR(w.WS_OVERLAPPEDWINDOW),
		)
		w.SetWindowPos(
			h,
			nil,
			area.left,
			area.top,
			area.right - area.left,
			area.bottom - area.top,
			flags,
		)
	} else {
		w.SetWindowLongPtrW(h, w.GWL_STYLE, n.windowed_style)
		w.SetWindowPlacement(h, &n.placement)
		w.SetWindowPos(
			h,
			nil,
			0,
			0,
			0,
			0,
			flags | w.SWP_NOMOVE | w.SWP_NOSIZE,
		)
	}
}

_set_visible :: proc(win: ^Window) {
	w.ShowWindow(
		win.native.hwnd,
		w.SW_HIDE if win.hidden else w.SW_SHOW,
	)
}
