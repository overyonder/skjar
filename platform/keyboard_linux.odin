#+private
package platform

import "../headless"
import "core:os"
import "core:strings"
import "core:sys/linux"
import "core:unicode/utf8"
import "keys"

// Wayland supplies the layout for the seat. Keep it, the modifiers and an
// unfinished accent with the owning connection.
Keyboard :: struct {
	layout:    keys.Keymap,
	mods:      keys.Modifiers,
	group:     int,
	typed:     [keys.LONGEST]keys.Sequence_Key, // An accent, waiting for its letter
	count:     int,
	preview:   [dynamic]u8,
	sequences: [dynamic]u8, // The user's own, from their Compose file
	asked:     bool, // Whether that has been read
}

close_keyboard :: proc(k: ^Keyboard) {
	keys.delete_keymap(&k.layout)
	delete(k.preview)
	delete(k.sequences)
	k^ = {}
}

load_keymap :: proc(
	k: ^Keyboard,
	fd: linux.Fd,
	format, size: u32,
) -> bool {
	if format != 1 || size == 0 do return false
	ptr, err := linux.mmap(
		0,
		uint(size),
		{.READ},
		{.PRIVATE},
		fd,
		0,
	)
	if err != .NONE || ptr == nil do return false
	defer linux.munmap(ptr, uint(size))
	if ([^]u8)(ptr)[size - 1] != 0 do return false

	layout: keys.Keymap
	if !keys.read_keymap(&layout, string(cstring(ptr))) do return false
	close_keyboard(k)
	k.layout = layout
	return true
}

typing_locale :: proc() -> string {
	for name in ([?]string{"LC_ALL", "LC_CTYPE", "LANG"}) {
		if value := os.get_env(name, context.temp_allocator); value != "" do return value
	}
	return ""
}

// Nobody waits for this file until the first accent.
read_own_sequences :: proc(k: ^Keyboard) {
	k.asked = true
	temp := context.temp_allocator
	home, config := os.get_env("HOME", temp), os.get_env("XDG_CONFIG_HOME", temp)
	if config == "" do config = strings.concatenate({home, "/.config"}, temp)
	list := make([dynamic]keys.Sequence, temp)
	for path in ([?]string{os.get_env("XCOMPOSEFILE", temp), strings.concatenate({config, "/XCompose"}, temp), strings.concatenate({home, "/.XCompose"}, temp)}) {
		if path != "" && add_sequences(path, home, &list) do break
	}
	// The last line that gives a sequence counts, and the first one is found.
	#reverse for s in list do keys.write_sequences({s}, &k.sequences)
}

add_sequences :: proc(path, home: string, list: ^[dynamic]keys.Sequence, depth := 0) -> bool {
	file, problem := os.read_entire_file(path, context.temp_allocator)
	if problem != nil do return false
	more := make([dynamic]string, context.temp_allocator)
	own := make([dynamic]keys.Sequence, context.temp_allocator)
	keys.read_sequences(string(file), &own, &more)
	for name in more {
		// %L is the table for the language, and that's built in.
		if depth > 4 || strings.contains(name, "%L") do continue
		full, _ := strings.replace_all(name, "%H", home, context.temp_allocator)
		add_sequences(full, home, list, depth + 1)
	}
	append(list, ..own[:])
	return true
}


// X11's numbers for the keys without a character of their own
layout_key :: proc(sym: keys.Symbol) -> headless.Key {
	F1, F24 :: 0xffbe, 0xffd5
	switch sym {
	case F1 ..= F24:             return headless.Key(int(headless.Key.F1) + int(sym) - F1)
	case 0xffe3, 0xffe4:         return .Ctrl
	case 0xffe1, 0xffe2:         return .Shift
	case 0xffe9, 0xffea:         return .Alt
	case 0xffeb, 0xffec:         return .Command // Super
	case 0xffe7, 0xffe8:         return .Command // Meta
	case 0xff1b:                 return .Escape
	case 0xff0d, 0xff8d:         return .Enter
	case 0x20, 0xff80:           return .Space
	case 0xff08:                 return .Backspace
	case 0xffff, 0xff9f:         return .Delete
	case 0xff63, 0xff9e:         return .Insert
	case 0xff09, 0xff89, 0xfe20: return .Tab
	case 0xff52, 0xff97:         return .Up
	case 0xff54, 0xff99:         return .Down
	case 0xff51, 0xff96:         return .Left
	case 0xff53, 0xff98:         return .Right
	case 0xff50, 0xff95:         return .Home
	case 0xff57, 0xff9c:         return .End
	case 0xff55, 0xff9a:         return .Page_Up
	case 0xff56, 0xff9b:         return .Page_Down
	case 0xffab:                 return .Plus
	case 0xffad:                 return .Minus
	case 0xffb0:                 return .Num0
	}
	return character_key(rune(sym))

}

desktop_key :: proc(
	win: ^Window,
	sym: keys.Symbol,
	down: bool,
) -> bool {
	key := layout_key(sym)
	i := win.input
	if down && key == .V && i != nil && (i.ctrl_down || i.command_down) && !i.alt_down do request_paste(win)
	key_event(win, key, down)
	if !down || i == nil do return false
	if i.ctrl_down {
		#partial switch key {
		case .Plus:
			i.zoom_steps += 1
		case .Minus:
			i.zoom_steps -= 1
		case .Num0:
			i.zoom_reset, i.zoom_steps = true, 0
		}
		return false
	}
	return !i.command_down
}

// When no input method takes a key, we can still compose it ourselves.
// Dead symbols have no Unicode value until the next key is pressed.
preview_key :: proc(win: ^Window, sym: keys.Symbol) {
	if win.listener == nil do return
	accents := [?]rune {
		'\u0060',
		'´',
		'^',
		'~',
		'¯',
		'˘',
		'˙',
		'¨',
		'˚',
		'˝',
		'ˇ',
		'¸',
		'˛',
	}
	ch := keys.character(sym)
	if sym >= keys.DEAD_KEYS && sym - keys.DEAD_KEYS < len(accents) do ch = accents[sym - keys.DEAD_KEYS]
	if ch < 32 || ch == 127 do return
	buf := &win.native.keyboard.preview
	bytes, count := utf8.encode_rune(ch)
	append(buf, ..bytes[:count])
	composition(win, string(buf^[:]))
}

reset_compose :: proc(win: ^Window) {
	k := &win.native.keyboard
	k.count = 0
	if len(k.preview) > 0 {
		clear(&k.preview)
		composition(win, "")
	}
}

// The modifiers as they are now
show_modifiers :: proc(win: ^Window) {
	i, mods := win.input, win.native.keyboard.mods
	if i == nil do return
	i.shift_down = keys.SHIFT <= mods
	i.ctrl_down = keys.CONTROL <= mods
	i.alt_down = keys.ALT <= mods
	i.command_down = keys.COMMAND <= mods
}

_letter_key :: proc(win: ^Window, letter: rune) -> (place: u8, known: bool) {
	if win == nil do return
	k := &win.native.keyboard
	for group in 0 ..< k.layout.count {
		// The desktop's numbers are the PC's and eight more.
		for code in u32(24) ..= 61 {
			s, _ := keys.key_symbol(&k.layout, code, {}, k.group + group)
			if keys.character(s) == letter do return u8(code - 8), true
		}
	}
	return 0, k.layout.count > 0
}

// By the layout's own number for the key, which X11 uses as well
press_key :: proc(win: ^Window, code: u32, down: bool) {
	k := &win.native.keyboard
	sym, several := keys.key_symbol(&k.layout, code, k.mods, k.group)
	// Shortcuts are Latin letters. Where the key has another alphabet now, take the
	// letter that it has in one of the user's other languages.
	pressed := sym
	for group := 0; layout_key(pressed) == .None && group < k.layout.count; group += 1 {
		pressed, _ = keys.key_symbol(&k.layout, code, {}, group)
	}
	// With no Latin letters in any of them, go by where the key lies on an English keyboard.
	if layout_key(pressed) == .None && code >= 24 && code < 24 + u32(len(english)) && english[code - 24] != ' ' {
		pressed = keys.Symbol(english[code - 24])
	}
	if !desktop_key(win, pressed, down) do return
	if several == nil do several = {sym}
	if len(several) == 1 && compose_key(win, sym) do return

	bytes: [128]u8
	size := 0
	for s in several {
		ch := keys.character(s)
		if ch < 32 || ch == 127 do continue
		letter, count := utf8.encode_rune(ch)
		size += copy(bytes[size:], letter[:count])
	}
	if size > 0 do commit_text(win, string(bytes[:size]))
}

// Whether the key went into an accent or a longer sequence
compose_key :: proc(win: ^Window, sym: keys.Symbol) -> bool {
	k := &win.native.keyboard
	if sym == keys.NOTHING || keys.is_modifier(sym) do return false
	if !k.asked do read_own_sequences(k)
	k.typed[k.count] = keys.sequence_key(sym)
	k.count += 1
	found, text := keys.find_sequence(k.typed[:k.count], typing_locale(), k.sequences[:])
	switch found {
	case .More:
		if k.count == len(k.typed) do reset_compose(win)
		else do preview_key(win, sym)
		return true
	case .Text:
		reset_compose(win)
		commit_text(win, text)
		return true
	case .Nothing:
	}
	waiting := k.count > 1
	reset_compose(win)
	return waiting
}
