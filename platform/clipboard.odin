#+private
package platform

import "core:unicode/utf8"

// Clipboard data belongs to another process. Keep one window-owned
// copy for this paste, with the same LF convention as editor commits.
store_paste :: proc(win: ^Window, text: string) -> string {
	if !utf8.valid_string(text) do return ""
	buf := &win.paste
	resize(buf, len(text))
	n := 0
	for b, i in transmute([]u8)text {
		if b == 0 do break
		if b == '\r' {
			if i + 1 < len(text) && text[i + 1] == '\n' do continue
			buf^[n] = '\n'
		} else do buf^[n] = b
		n += 1
	}
	resize(buf, n)
	return string(buf^[:])
}
