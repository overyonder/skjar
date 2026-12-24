#+build windows
package platform

import "core:mem"
import w "core:sys/windows"

foreign import user32 "system:User32.lib"

@(default_calling_convention = "system")
foreign user32 {
	UpdateLayeredWindow :: proc(
		hwnd: w.HWND, screen: w.HDC, place: ^w.POINT, size: ^w.SIZE, source: w.HDC, from: ^w.POINT,
		key: w.COLORREF, blend: ^w.BLENDFUNCTION, flags: w.DWORD,
	) -> w.BOOL ---
}

foreign import shell32 "system:Shell32.lib"

@(default_calling_convention = "system")
foreign shell32 {
	SHQueryUserNotificationState :: proc(state: ^i32) -> w.HRESULT ---
}

Notice :: struct {
	hwnd: w.HWND,
}

// A layered window holds its own picture, with see-through corners. It stays
// above other programs and leaves them the focus, the keys and the pointer.
show_notice :: proc(win: ^Window, pixels: []u32, width, height: int, scale: f32) -> bool {
	hide_notice(win)
	// Nothing shows above a program that has the whole screen to itself.
	RUNNING_D3D_FULL_SCREEN :: 3
	state: i32
	if SHQueryUserNotificationState(&state) == 0 && state == RUNNING_D3D_FULL_SCREEN do return false
	c := &win.native.notice
	monitor := w.MonitorFromWindow(w.GetForegroundWindow(), .MONITOR_DEFAULTTONEAREST)
	info := w.MONITORINFO{cbSize = size_of(w.MONITORINFO)}
	if !w.GetMonitorInfoW(monitor, &info) do return false
	class := w.WNDCLASSEXW {
		cbSize        = size_of(w.WNDCLASSEXW),
		hInstance     = win.native.instance,
		lpfnWndProc   = w.DefWindowProcW,
		lpszClassName = w.L("SkjarNotice"),
	}
	if w.RegisterClassExW(&class) == 0 && !w.GetClassInfoExW(class.hInstance, class.lpszClassName, &class) do return false
	area := info.rcMonitor
	place := w.POINT{(area.left + area.right - i32(width)) / 2, area.bottom - i32(height) - i32(NOTICE_MARGIN*scale)}
	c.hwnd = w.CreateWindowExW(
		w.WS_EX_LAYERED | w.WS_EX_TRANSPARENT | w.WS_EX_TOOLWINDOW | w.WS_EX_NOACTIVATE | w.WS_EX_TOPMOST,
		class.lpszClassName, w.L("Notice"), w.WS_POPUP, place.x, place.y, i32(width), i32(height), nil, nil, class.hInstance, nil,
	)
	if c.hwnd == nil do return false
	screen := w.GetDC(nil)
	defer w.ReleaseDC(nil, screen)
	dc := w.CreateCompatibleDC(screen)
	defer w.DeleteDC(dc)
	header := w.BITMAPINFO{bmiHeader = {
		biSize = size_of(w.BITMAPINFOHEADER), biWidth = i32(width), biHeight = -i32(height),
		biPlanes = 1, biBitCount = 32, biCompression = w.BI_RGB,
	}}
	bits: rawptr
	bitmap := w.CreateDIBSection(dc, &header, w.DIB_RGB_COLORS, &bits, nil, 0)
	if bitmap == nil {
		hide_notice(win)
		return false
	}
	defer w.DeleteObject(w.HGDIOBJ(bitmap))
	mem.copy(bits, raw_data(pixels), width*height*4)
	old := w.SelectObject(dc, w.HGDIOBJ(bitmap))
	defer w.SelectObject(dc, old)
	size, from := w.SIZE{i32(width), i32(height)}, w.POINT{}
	blend := w.BLENDFUNCTION{BlendOp = w.AC_SRC_OVER, SourceConstantAlpha = 255, AlphaFormat = w.AC_SRC_ALPHA}
	ULW_ALPHA :: 2
	if !UpdateLayeredWindow(c.hwnd, screen, &place, &size, dc, &from, 0, &blend, ULW_ALPHA) {
		hide_notice(win)
		return false
	}
	w.ShowWindow(c.hwnd, w.SW_SHOWNOACTIVATE)
	return true
}

hide_notice :: proc(win: ^Window) {
	if win == nil do return
	c := &win.native.notice
	if c.hwnd != nil do w.DestroyWindow(c.hwnd)
	c.hwnd = nil
}
