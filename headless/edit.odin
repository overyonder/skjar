package headless

import "core:unicode/utf8"

// Edit caller-owned UTF-8. With no cursor, edit at the end and
// leave arrow keys to the surrounding list. Never split a rune.
edit :: proc(
	buf: []u8,
	used: ^int,
	key: Key,
	ctrl: bool,
	cursor: ^int = nil,
) -> bool {
	at := cursor == nil ? used^ : cursor^
	left, right := at, at
	#partial switch key {
	case .Home:
		at = 0
	case .End:
		at = used^
	case .A:
		if !ctrl do return false
		left, right = 0, used^
	case .Left, .Backspace:
		if at == 0 do return false
		_, n := utf8.decode_last_rune(string(buf[:at]))
		if key == .Left do at -= n
		else do left -= n
	case .Right, .Delete:
		if at >= used^ do return false
		_, n := utf8.decode_rune(string(buf[at:used^]))
		if key == .Right do at += n
		else do right += n
	case:
		return false
	}
	if left != right {
		copy(buf[left:], buf[right:used^])
		old := used^
		used^ -= right - left
		clear_bytes := buf[used^:old]
		for &v in clear_bytes do v = 0
		at = left
	}
	if cursor != nil do cursor^ = at
	return left != right
}

insert :: proc(
	buf: []u8,
	used: ^int,
	text: string,
	cursor: ^int = nil,
) -> bool {
	if text == "" || len(text) > len(buf) - used^ do return false
	at := cursor == nil ? used^ : cursor^
	if at < used^ do copy(buf[at + len(text):], buf[at:used^])
	copy(buf[at:], text)
	used^ += len(text)
	if cursor != nil do cursor^ += len(text)
	return true
}

// Report a key without consuming it.
pressed :: proc(input: ^Input, key: Key) -> bool {
	for k in input_keys(input) do if k == key do return true
	return false
}

// Query fields share shortcuts with the surrounding list. Return
// whether filtering needs to run again, including a typed slash.
query_keys :: proc(
	input: ^Input,
	buf: []u8,
	used: ^int,
	cursor: ^int = nil,
) -> (
	changed: bool,
) {
	for key in input_keys(input) {
		changed |= edit(buf, used, key, input.ctrl_down, cursor)
	}
	if !input.ctrl_down do changed |= insert(buf, used, input_text(input), cursor)
	return
}

// Bytewise ASCII case folding for picker labels and paths.
// Keep non-ASCII bytes intact, as in the input snapshot.
matches :: proc(value, query: string) -> bool {
	if len(query) == 0 do return true
	if len(query) > len(value) do return false
	for start in 0 ..< (len(value) - len(query) + 1) {
		for i in 0 ..< len(query) {
			a, b := value[start + i], query[i]
			if a != b {
				if a >= 'A' && a <= 'Z' do a += 'a' - 'A'
				if b >= 'A' && b <= 'Z' do b += 'a' - 'A'
				if a != b do break
			}
			if i + 1 == len(query) do return true
		}
	}
	return false
}
