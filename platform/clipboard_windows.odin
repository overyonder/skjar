#+private
package platform

import w "core:sys/windows"
import "core:unicode/utf16"

read_clipboard :: proc(user: rawptr) -> string {
	win := (^Window)(user)
	if !w.OpenClipboard(win.native.hwnd) do return ""
	defer w.CloseClipboard()
	h := w.GetClipboardData(w.CF_UNICODETEXT)
	if h == nil do return ""
	ptr := ([^]u16)(w.GlobalLock(w.HGLOBAL(h)))
	if ptr == nil do return ""
	defer w.GlobalUnlock(w.HGLOBAL(h))
	units := ptr[:int(w.GlobalSize(h)) / 2]
	for u, i in units {
		if u == 0 {
			resize(&win.paste, i * 3)
			n := utf16.decode_to_utf8(win.paste[:], units[:i])
			return store_paste(win, string(win.paste[:n]))
		}
	}
	return ""
}

write_clipboard :: proc(
	user: rawptr,
	text: string,
) -> (
	ok: bool,
) {
	win := (^Window)(user)
	// Each UTF-8 byte produces at most one UTF-16 unit. Windows
	// requires a CR before each line feed and a trailing NUL.
	count := len(text) + 1
	for b in transmute([]u8)text do if b == '\n' do count += 1
	h := w.GlobalAlloc(w.GMEM_MOVEABLE, w.SIZE_T(count * 2))
	if h == nil do return false
	defer if !ok do w.GlobalFree(h)
	ptr := ([^]u16)(w.GlobalLock(w.HGLOBAL(h)))
	if ptr == nil do return false
	units := ptr[:count]
	n, first := 0, 0
	for b, i in transmute([]u8)text {
		if b != '\n' do continue
		n += utf16.encode_string(units[n:], text[first:i])
		units[n], units[n + 1] = '\r', '\n'
		n += 2
		first = i + 1
	}
	n += utf16.encode_string(units[n:], text[first:])
	units[n] = 0
	w.GlobalUnlock(w.HGLOBAL(h))
	if !w.OpenClipboard(win.native.hwnd) do return false
	defer w.CloseClipboard()
	if !w.EmptyClipboard() do return false
	return(
		w.SetClipboardData(w.CF_UNICODETEXT, w.HANDLE(h)) !=
		nil \
	)
}
