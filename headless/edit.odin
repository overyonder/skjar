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
