package platform

import "base:runtime"
import "core:sync"
import w "core:sys/windows"

Display :: struct {
	monitor: w.HMONITOR,
	rect:    w.RECT,
	label:   [128]u8,
	used:    int,
}

Marquee_Frame :: struct {
	reserved: u32,
	pixels:   []u32,
	w, h:     int,
	key:      u64,
	inner:    [2]int,
}

Marquee_Output :: struct {
	frames:  [3]Marquee_Frame,
	pending: ^Marquee_Frame,
	current: ^Marquee_Frame,
	hwnd:    w.HWND,
	target:  Marquee_Target,
}

collect_display :: proc "system" (
	monitor: w.HMONITOR,
	dc: w.HDC,
	rect: ^w.RECT,
	data: w.LPARAM,
) -> w.BOOL {
	context = runtime.default_context()
	n := (^Native_Window)(uintptr(data))
	info := w.MONITORINFOEXW {
		cbSize = size_of(w.MONITORINFOEXW),
	}
	if w.GetMonitorInfoW(monitor, cast(^w.MONITORINFO)&info) {
		d := Display {
			monitor = monitor,
			rect    = info.rcMonitor,
		}
		count := 0
		for count < len(info.szDevice) && info.szDevice[count] != 0 do count += 1
		d.used = len(
			w.utf16_to_utf8(d.label[:], info.szDevice[:count]),
		)
		if d.used > 0 do append(&n.outputs, d)
	}
	return true
}

refresh_displays :: proc(win: ^Window) {
	hide_marquee(win)
	clear(&win.native.outputs)
	w.EnumDisplayMonitors(
		nil,
		nil,
		collect_display,
		w.LPARAM(uintptr(&win.native)),
	)
}

marquee_count :: proc(win: ^Window) -> int {
	return win != nil ? len(win.native.outputs) : 0
}

window_monitor :: proc(win: ^Window) -> w.HMONITOR {
	return w.MonitorFromWindow(
		win.native.hwnd,
		.MONITOR_DEFAULTTONEAREST,
	)
}

marquee_connector :: proc(
	win: ^Window,
	i: int,
) -> (
	name: string,
	inside: bool,
) {
	if i < 0 || i >= marquee_count(win) do return
	d := &win.native.outputs[i]
	return string(d.label[:d.used]),
		d.monitor == window_monitor(win)
}

marquee_target :: proc(
	win: ^Window,
	name: string,
) -> (
	t: Marquee_Target,
	issue: string,
) {
	if name == "" do return
	for i in 0 ..< marquee_count(win) {
		label, inside := marquee_connector(win, i)
		if label != name do continue
		if inside do return {}, "Move the main window off this display to show the marquee."
		r := win.native.outputs[i].rect
		return {
				u32(i + 1),
				int(r.right - r.left),
				int(r.bottom - r.top),
			},
			""
	}
	return {}, "Waiting for this display to reconnect."
}

map_marquee :: proc(f: ^Marquee_Frame) -> bool {
	if f.pixels == nil do f.pixels = make([]u32, MARQUEE_BYTES / 4, runtime.heap_allocator())
	return f.pixels != nil
}

marquee_proc :: proc "system" (
	hwnd: w.HWND,
	msg: u32,
	wp: w.WPARAM,
	lp: w.LPARAM,
) -> w.LRESULT {
	context = runtime.default_context()
	switch msg {
	case w.WM_NCCREATE:
		create := (^w.CREATESTRUCTW)(uintptr(lp))
		w.SetWindowLongPtrW(
			hwnd,
			w.GWLP_USERDATA,
			w.LONG_PTR(uintptr(create.lpCreateParams)),
		)
	case w.WM_NCHITTEST:
		return w.HTTRANSPARENT
	case w.WM_ERASEBKGND:
		return 1
	case w.WM_PAINT:
		m := (^Marquee_Output)(
			uintptr(w.GetWindowLongPtrW(hwnd, w.GWLP_USERDATA)),
		)
		ps: w.PAINTSTRUCT
		dc := w.BeginPaint(hwnd, &ps)
		defer w.EndPaint(hwnd, &ps)
		if f := m.current; f != nil && dc != nil {
			info := w.BITMAPINFO {
				bmiHeader = {
					biSize = size_of(w.BITMAPINFOHEADER),
					biWidth = i32(f.w),
					biHeight = -i32(f.h),
					biPlanes = 1,
					biBitCount = 32,
					biCompression = w.BI_RGB,
				},
			}
			w.StretchDIBits(
				dc,
				0,
				0,
				i32(m.target.w),
				i32(m.target.h),
				0,
				0,
				i32(f.w),
				i32(f.h),
				raw_data(f.pixels),
				&info,
				w.DIB_RGB_COLORS,
				w.SRCCOPY,
			)
		}
		return 0
	case w.WM_DESTROY:
		m := (^Marquee_Output)(
			uintptr(w.GetWindowLongPtrW(hwnd, w.GWLP_USERDATA)),
		)
		m.hwnd = nil
	}
	return w.DefWindowProcW(hwnd, msg, wp, lp)
}

present_marquee :: proc(
	win: ^Window,
	target: Marquee_Target,
	key: u64,
) -> bool {
	m := &win.native.marquee
	if target.id == 0 ||
	   int(target.id) > len(win.native.outputs) ||
	   key == 0 {
		hide_marquee(win)
		return true
	}
	f := sync.atomic_exchange(&m.pending, nil)
	if f != nil && f.key != key {
		return_marquee(f)
		f = nil
	}
	if m.target != target || (m.current != nil && m.current.key != key) do hide_marquee(win)
	if f == nil do return true
	return_marquee(m.current)
	m.current, m.target = f, target
	if m.hwnd == nil {
		class := w.WNDCLASSEXW {
			cbSize        = size_of(w.WNDCLASSEXW),
			hInstance     = win.native.instance,
			lpfnWndProc   = marquee_proc,
			lpszClassName = w.L("SkjarMarquee"),
		}
		if w.RegisterClassExW(&class) == 0 && !w.GetClassInfoExW(class.hInstance, class.lpszClassName, &class) do return false
		r := win.native.outputs[target.id - 1].rect
		m.hwnd = w.CreateWindowExW(
			w.WS_EX_TOOLWINDOW |
			w.WS_EX_NOACTIVATE |
			w.WS_EX_TOPMOST,
			class.lpszClassName,
			w.L("Marquee"),
			w.WS_POPUP,
			r.left,
			r.top,
			i32(target.w),
			i32(target.h),
			nil,
			nil,
			class.hInstance,
			m,
		)
		if m.hwnd == nil do return false
		w.ShowWindow(m.hwnd, w.SW_SHOWNOACTIVATE)
	}
	w.InvalidateRect(m.hwnd, nil, false)
	return true
}

hide_marquee :: proc(win: ^Window) {
	if win == nil do return
	m := &win.native.marquee
	if m.hwnd != nil do w.DestroyWindow(m.hwnd)
	return_marquee(m.current)
	m.current, m.target = nil, {}
	return_marquee(sync.atomic_exchange(&m.pending, nil))
}

stop_marquee :: proc(win: ^Window) {
	hide_marquee(win)
}

release_marquee :: proc(n: ^Native_Window) {
	for &f in n.marquee.frames do delete(f.pixels, runtime.heap_allocator())
}
