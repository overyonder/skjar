#+private
package platform

import w "core:sys/windows"
import "core:unicode/utf16"

foreign import imm32 "system:Imm32.lib"
@(default_calling_convention = "system")
foreign imm32 {
	ImmGetContext            :: proc(hwnd: w.HWND) -> rawptr ---
	ImmReleaseContext        :: proc(hwnd: w.HWND, im: rawptr) -> w.BOOL ---
	ImmGetCompositionStringW :: proc(im: rawptr, index: u32, buf: rawptr, bytes: u32) -> i32 ---
}

// The listener copies borrowed event data before returning. Leave the
// result string to DefWindowProcW, which sends WM_CHAR once per unit.
ime_preedit :: proc(win: ^Window, flags: w.LPARAM) {
	GCS_COMPSTR :: 8
	if win.listener == nil || flags & GCS_COMPSTR == 0 do return
	hwnd := win.native.hwnd
	im := ImmGetContext(hwnd)
	if im == nil do return
	defer ImmReleaseContext(hwnd, im)
	size := ImmGetCompositionStringW(im, GCS_COMPSTR, nil, 0)
	if size < 0 do return
	units := make([]u16, size / 2)
	defer delete(units)
	n := ImmGetCompositionStringW(
		im,
		GCS_COMPSTR,
		raw_data(units),
		u32(len(units) * 2),
	)
	if n < 0 || n > i32(len(units) * 2) do return
	text := make([]u8, n / 2 * 3)
	defer delete(text)
	count := utf16.decode_to_utf8(text, units[:n / 2])
	win.listener(win, Composition{string(text[:count])})
	win.needs_redraw = true
}

accept_files :: proc(win: ^Window, enabled: bool) {
	w.DragAcceptFiles(win.native.hwnd, w.BOOL(enabled))
}

drop_files :: proc(win: ^Window, drop: w.HDROP) {
	defer w.DragFinish(drop)
	if win.listener == nil do return
	count := w.DragQueryFileW(drop, 0xffffffff, nil, 0)
	paths := make([dynamic]string, 0, count)
	defer {
		for path in paths do delete(path)
		delete(paths)
	}
	units: [dynamic]u16
	defer delete(units)
	for i in 0 ..< count {
		n := w.DragQueryFileW(drop, i, nil, 0)
		if n == 0 do continue
		resize(&units, n + 1)
		if w.DragQueryFileW(drop, i, raw_data(units), n + 1) != n do continue
		path := make([]u8, 3 * n)
		written := utf16.decode_to_utf8(path, units[:n])
		append(&paths, string(path[:written]))
	}
	if len(paths) > 0 {
		win.listener(win, Files_Dropped{paths[:]})
		win.needs_redraw = true
	}
}
