package headless

import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// All offsets are UTF-8 byte boundaries. Keep this state beside
// the view rather than in the value used for filtering or saving.
Caret :: struct {
	at, mark, first: int,
	view_end:        int,
	view_width, pan: f32,
	// Visual neighbours at the last painted byte position.
	// An all-zero value uses the ordinary logical order.
	visual:          [3]i32,
	ready, dragging, rtl: bool,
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
	submitted_by:                                 Key,
}

pressed :: proc(input: ^Input, key: Key) -> bool {
	if key in input.consumed do return false
	for k, i in input_keys(input) do if k == key && !stroke(input, i).repeat do return true
	return false
}

// Modifiers belong to the keystroke. A slow frame can receive the
// entire chord, including the release of Control or Command.
@(private)
shortcut_at :: proc(input: ^Input, key: Key) -> int {
	if key in input.consumed do return -1
	for k, i in input_keys(input) {
		if k != key do continue
		s := stroke(input, i)
		if s.repeat || .Alt in s.modifiers do continue
		if .Ctrl in s.modifiers || .Command in s.modifiers do return i
	}
	return -1
}

shortcut :: proc(input: ^Input, key: Key) -> bool {
	return shortcut_at(input, key) >= 0
}

set_caret :: proc(c: ^Caret, at: int, selecting := false) {
	c.at, c.ready = at, true
	c.view_width = 0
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

// Offsets strictly after the replaced range shift together.
// Only incoming bytes need to be searched for hard breaks.
@(private)
splice_lines :: proc(
	lines: ^[dynamic]int,
	a, b: int,
	text: string,
) {
	first, _ := slice.binary_search(lines^[:], a + 1)
	end := first
	if a != b do end, _ = slice.binary_search(lines^[:], b + 1)
	breaks := 0
	for byte in transmute([]u8)text do if byte == '\n' do breaks += 1
	before := len(lines^)
	after := before + breaks - (end - first)
	if after > before do resize(lines, after)
	if first + breaks != end do copy(lines^[first + breaks:], lines^[end:before])
	if after < before do resize(lines, after)
	if breaks > 0 {
		at := first
		for byte, i in transmute([]u8)text {
			if byte != '\n' do continue
			lines^[at] = a + i + 1
			at += 1
		}
	}
	delta := a + len(text) - b
	if delta != 0 do for &offset in lines^[first + breaks:] do offset += delta
}

// Replace atomically. A full field never loses a selection
// merely because the replacement would not fit.
replace :: proc(
	buf: []u8,
	used: ^int,
	c: ^Caret,
	text: string,
	lines: ^[dynamic]int = nil,
) -> bool {
	a, b := selection(c)
	next := used^ - (b - a) + len(text)
	if next > len(buf) do return false
	if lines != nil do splice_lines(lines, a, b, text)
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

// SetValue replaces the whole field, including with an empty
// string. Keep ordinary key commits and the clipboard separate.
@(private)
valid_replacement :: proc(e: Reader_Editor, text: string) -> bool {
	if len(text) > e.limit do return false
	if e.hex {
		for ch in text {
			if ch >= '0' && ch <= '9' do continue
			if ch >= 'A' && ch <= 'F' do continue
			if ch >= 'a' && ch <= 'f' do continue
			return false
		}
		return true
	}
	#partial switch e.kind {
	case .Text:
		for ch in text do if ch < ' ' do return false
		return true
	case .Integer, .Decimal:
		c: Caret
		return numeric("", text, &c, e.kind)
	case .Multiline:
		return true
	}
	return false
}

take_replacement :: #force_inline proc(
	input: ^Input, owner, buffer: rawptr, kind: Entry, hex := false,
) -> (string, bool) {
	edit := input.replacement
	if edit == nil || edit.reader == nil do return "", false
	// A page shortcut can move focus between fields sharing a
	// caret even before the host declares the new page scope.
	r, e := edit.reader, edit.target
	if e.owner != uintptr(owner) || e.buffer != uintptr(buffer) ||
	   e.kind != kind || e.hex != hex || r.build.scope != r.public.scope ||
	   e.index >= len(r.public.items) || r.build.layer != r.public.items[e.index].layer {
		return "", false
	}
	edit.reader = nil
	return string(edit.text[:]), true
}

@(private)
insert_commit :: proc(
	buf: []u8,
	used: ^int,
	c: ^Caret,
	kind: Entry,
	lines: ^[dynamic]int,
	text: string,
	result: ^Edit,
) {
	if text == "" || kind == .Read_Only do return
	if kind == .Integer || kind == .Decimal {
		if !numeric(string(buf[:used^]), text, c, kind) do return
	}
	if replace(buf, used, c, text, lines) do result.changed = true
	else do result.full = true
}

// Share one editor between fields, paths, queries and text areas.
// Vertical navigation can be supplied by the visible line index.
edit_input :: proc(
	input: ^Input,
	buf: []u8,
	used: ^int,
	c: ^Caret,
	kind: Entry = .Text,
	lines: ^[dynamic]int = nil,
) -> (
	result: Edit,
) {
	return edit_range(
		input,
		buf,
		used,
		c,
		kind,
		lines,
		0,
		len(input_keys(input)),
	)
}

// Split only batches containing focus changes. A tab is a delimiter,
// never a submit in the field that receives the focus.
edit_field :: proc(
	f: ^Frame,
	id: u64,
	buf: []u8,
	used: ^int,
	c: ^Caret,
	kind: Entry = .Text,
) -> (
	result: Edit,
) {
	if f.activated == id do f.activated = 0
	if f.tab_count == 0 || f.input.key_count == 0 {
		if f.focus != id do return
		result = edit_input(f.input, buf, used, c, kind)
		if result.submitted || result.cancelled do f.focus, f.tab_anchor = 0, id
		return
	}
	first := 0
	for i in 0 ..= f.tab_count {
		owner, end := f.focus, len(input_keys(f.input))
		if i < f.tab_count {
			tab :=
				i < len(f.tabs) ? f.tabs[i] : f.input.buffer.tabs[i - len(f.tabs)]
			owner, end = tab.id, tab.before
		}
		if owner == id {
			edit := edit_range(
				f.input,
				buf,
				used,
				c,
				kind,
				nil,
				first,
				end,
			)
			result.handled = true
			result.full |= edit.full
			result.changed |= edit.changed
			result.cancelled |= edit.cancelled
			if edit.submitted {
				result.submitted = true
				result.submitted_by = edit.submitted_by
			}
			if i == f.tab_count && (edit.submitted || edit.cancelled) do f.focus, f.tab_anchor = 0, id
		}
		first = end + 1
	}
	return
}

@(private)
edit_range :: proc(
	input: ^Input,
	buf: []u8,
	used: ^int,
	c: ^Caret,
	kind: Entry,
	lines: ^[dynamic]int,
	first, last: int,
) -> (
	result: Edit,
) {
	sync_caret(c, string(buf[:used^]))
	result.handled = true
	read_only := kind == .Read_Only
	if !read_only && kind != .Password {
		if value, ok := take_replacement(input, c, raw_data(buf), kind); ok {
			if len(value) > len(buf) {
				result.full = true
				return
			}
			c.at, c.mark = used^, 0
			result.changed = replace(buf, used, c, value, lines)
		}
	}
	text := input_text(input)
	if input.ctrl_down && !input.committed do text = ""
	pos := 0
	keys := input_keys(input)
	if first > 0 do pos = int(stroke(input, first - 1).offset)
	if last < len(keys) do text = text[:min(len(text), int(stroke(input, last).offset))]
	result.full = input.overflow
	for i in first ..< last {
		key := keys[i]
		event := stroke(input, i)
		end := min(len(text), int(event.offset))
		if end > pos {
			insert_commit(
				buf,
				used,
				c,
				kind,
				lines,
				text[pos:end],
				&result,
			)
			pos = end
		}
		s := string(buf[:used^])
		a, b := selection(c)
		at := c.at
		ctrl :=
			.Ctrl in event.modifiers ||
			.Command in event.modifiers
		shift := .Shift in event.modifiers
		#partial switch key {
		case .Tab,
		     .Enter,
		     .Escape,
		     .Space,
		     .Left,
		     .Right,
		     .Backspace,
		     .Delete,
		     .Home,
		     .End:
			input.consumed += {key}
		case .A:
			if ctrl do input.consumed += {.A}
		}
		#partial switch key {
		case .Escape:
			result.cancelled = true
			return
		case .Tab:
			if kind == .Multiline && !ctrl {
				if replace(buf, used, c, "    ", lines) do result.changed = true
				else do result.full = true
				continue
			}
			result.submitted, result.submitted_by = true, key
			return
		case .Enter:
			if kind != .Multiline || ctrl {
				result.submitted, result.submitted_by =
					true, key
				return
			}
			if replace(buf, used, c, "\n", lines) do result.changed = true
			else do result.full = true
			continue
		case .A:
			if ctrl do c.mark, c.at = 0, len(s)
			continue
		case .C, .X, .V:
			if !ctrl || .Alt in event.modifiers || input.buffer == nil do continue
			board := &input.buffer.clipboard
			if key == .V {
				if board.read == nil do continue
				input.consumed += {.V}
				if read_only do continue
				clip := board.read(board.user)
				if kind != .Multiline {
					if newline := strings.index_any(clip, "\r\n"); newline >= 0 do clip = clip[:newline]
				}
				insert_commit(
					buf,
					used,
					c,
					kind,
					lines,
					clip,
					&result,
				)
			} else {
				if board.write == nil do continue
				input.consumed += {key}
				if kind == .Password || a == b || (key == .X && read_only) do continue
				if board.write(board.user, s[a:b]) &&
				   key == .X {
					replace(buf, used, c, "", lines)
					result.changed = true
				}
			}
			continue
		case .Home:
			if lines != nil && !ctrl {
				for at > 0 && s[at - 1] != '\n' do at -= 1
			} else do at = 0
		case .End:
			if lines != nil && !ctrl {
				for at < len(s) && s[at] != '\n' do at += 1
			} else do at = len(s)
		case .Left, .Right:
			forward := (key == .Right) != c.rtl
			if !shift && a != b {
				at = forward ? b : a
			} else if ctrl {
				at = word(s, at, forward)
			} else if c.visual[1] == i32(at)+1 &&
			          boundary(s, int(c.visual[key == .Left ? 0 : 2])) {
				at = int(c.visual[key == .Left ? 0 : 2])
			} else {
				at = forward ? right(s, at) : left(s, at)
			}
		case .Delete, .Backspace:
			if read_only do continue
			if a == b {
				forward := key == .Delete
				if ctrl do c.mark = word(s, at, forward)
				else do c.mark = forward ? right(s, at) : left(s, at)
			}
			if c.mark != c.at {
				replace(buf, used, c, "", lines)
				result.changed = true
			}
			continue
		case:
			continue
		}
		set_caret(c, at, shift)
	}
	if pos < len(text) do insert_commit(buf, used, c, kind, lines, text[pos:], &result)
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
	if at := shortcut_at(input, .F); at >= 0 {
		focus^ = true
		set_caret(c, used^)
		c.mark = 0
		input.consumed += {.F}
		// The first letters of the search can arrive in the same frame.
		result = edit_range(input, buf, used, c, .Text, nil, at+1, len(input_keys(input)))
	} else if !focus^ && input_text(input) == "/" {
		focus^, result.handled = true, true
		set_caret(c, used^)
		return
	} else {
		if !focus^ do return
		result = edit_input(input, buf, used, c)
	}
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
