package headless

import "core:unicode/utf8"

// All offsets are UTF-8 byte boundaries. Keep this state beside
// the view rather than in the value used for filtering or saving.
Caret :: struct {
	at, mark, first: int,
	ready, dragging: bool,
}

Entry :: enum {
	Text,
	Password,
	Integer,
	Decimal,
	Multiline,
	Read_Only,
}

Edit :: struct {
	changed, submitted, cancelled, full, handled: bool,
}

pressed :: proc(input: ^Input, key: Key) -> bool {
	for k in input_keys(input) do if k == key do return true
	return false
}

set_caret :: proc(c: ^Caret, at: int, selecting := false) {
	c.at, c.ready = at, true
	if !selecting do c.mark = at
}

selection :: #force_inline proc(
	c: ^Caret,
) -> (
	start, end: int,
) {
	return min(c.at, c.mark), max(c.at, c.mark)
}

@(private)
boundary :: #force_inline proc(s: string, i: int) -> bool {
	return(
		i >= 0 &&
		(i == len(s) || i < len(s) && s[i] & 0xc0 != 0x80) \
	)
}

sync_caret :: proc(c: ^Caret, s: string) {
	if !c.ready || !boundary(s, c.at) || !boundary(s, c.mark) {
		c^ = {
			at    = len(s),
			mark  = len(s),
			ready = true,
		}
	} else if !boundary(s, c.first) {
		c.first = 0
	}
}

@(private)
left :: proc(s: string, i: int) -> int {
	if i <= 0 do return 0
	_, n := utf8.decode_last_rune(s[:i])
	return i - n
}

@(private)
right :: proc(s: string, i: int) -> int {
	if i >= len(s) do return len(s)
	_, n := utf8.decode_rune(s[i:])
	return i + n
}

@(private)
word :: proc(s: string, i: int, forward: bool) -> int {
	at := i
	if forward {
		for at < len(s) && s[at] > ' ' do at = right(s, at)
		for at < len(s) && s[at] <= ' ' do at = right(s, at)
	} else {
		for at > 0 && s[at - 1] <= ' ' do at = left(s, at)
		for at > 0 && s[at - 1] > ' ' do at = left(s, at)
	}
	return at
}

// Replace atomically. A full field never loses a selection
// merely because the replacement would not fit.
replace :: proc(
	buf: []u8,
	used: ^int,
	c: ^Caret,
	text: string,
) -> bool {
	a, b := selection(c)
	next := used^ - (b - a) + len(text)
	if next > len(buf) do return false
	if b != a + len(text) do copy(buf[a + len(text):], buf[b:used^])
	copy(buf[a:], text)
	for i in next ..< used^ do buf[i] = 0
	used^ = next
	set_caret(c, a + len(text))
	if c.first > a do c.first = a
	return true
}

@(private)
numeric :: proc(
	s, text: string,
	c: ^Caret,
	kind: Entry,
) -> bool {
	a, b := selection(c)
	dot := false
	for ch, i in text {
		if ch >= '0' && ch <= '9' do continue
		if ch == '-' && a + i == 0 do continue
		if ch != '.' || dot || kind != .Decimal do return false
		dot = true
	}
	if b < len(s) && s[b] == '-' do return false
	if dot {
		for ch in s[:a] do if ch == '.' do return false
		for ch in s[b:] do if ch == '.' do return false
	}
	return true
}

// Share one editor between fields, paths, queries and text areas.
// Vertical navigation can be supplied by the visible line index.
edit_input :: proc(
	input: ^Input,
	buf: []u8,
	used: ^int,
	c: ^Caret,
	kind: Entry = .Text,
) -> (
	result: Edit,
) {
	sync_caret(c, string(buf[:used^]))
	result.handled = true
	read_only := kind == .Read_Only
	for key in input_keys(input) {
		s := string(buf[:used^])
		a, b := selection(c)
		at := c.at
		ctrl, shift := input.ctrl_down, input.shift_down
		#partial switch key {
		case .Escape:
			result.cancelled = true
			return
		case .Tab:
			result.submitted = true
			return
		case .Enter:
			if kind != .Multiline || ctrl {
				result.submitted = true
				return
			}
			if replace(buf, used, c, "\n") do result.changed = true
			else do result.full = true
			continue
		case .A:
			if ctrl do c.mark, c.at = 0, len(s)
			continue
		case .Home:
			if kind == .Multiline && !ctrl {
				for at > 0 && s[at - 1] != '\n' do at -= 1
			} else do at = 0
		case .End:
			if kind == .Multiline && !ctrl {
				for at < len(s) && s[at] != '\n' do at += 1
			} else do at = len(s)
		case .Left, .Right:
			forward := key == .Right
			if !shift && a != b do at = forward ? b : a
			else if ctrl do at = word(s, at, forward)
			else do at = forward ? right(s, at) : left(s, at)
		case .Delete, .Backspace:
			if read_only do continue
			if a == b {
				forward := key == .Delete
				if ctrl do c.mark = word(s, at, forward)
				else do c.mark = forward ? right(s, at) : left(s, at)
			}
			if c.mark != c.at {
				replace(buf, used, c, "")
				result.changed = true
			}
			continue
		case:
			continue
		}
		set_caret(c, at, shift)
	}
	if read_only || input.ctrl_down || input.text_len == 0 do return
	text := input_text(input)
	if kind == .Integer || kind == .Decimal {
		if !numeric(string(buf[:used^]), text, c, kind) do return
	}
	if replace(buf, used, c, text) do result.changed = true
	else do result.full = true
	return
}

search_keys :: proc(
	input: ^Input,
	buf: []u8,
	used: ^int,
	focus: ^bool,
	c: ^Caret,
) -> (
	result: Edit,
) {
	if !focus^ && input_text(input) == "/" ||
	   input.ctrl_down && pressed(input, .F) {
		focus^, result.handled = true, true
		set_caret(c, used^)
		return
	}
	if !focus^ do return
	result = edit_input(input, buf, used, c)
	if result.submitted || result.cancelled do focus^ = false
	if result.cancelled {
		result.changed = used^ != 0
		for &v in buf[:used^] do v = 0
		used^, c^ = 0, {}
	}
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
