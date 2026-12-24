#+private
package platform

import "../headless"
import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:unicode/utf8"
import "keys"
import x "vendor:x11/xlib"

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

locale_once: sync.Once
init_x_locale :: proc() {
	libc.setlocale(.CTYPE, "")
	x.SetLocaleModifiers("")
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
	if config == "" do config = fmt.tprintf("%s/.config", home)
	list := make([dynamic]keys.Sequence, temp)
	for path in ([?]string{os.get_env("XCOMPOSEFILE", temp), fmt.tprintf("%s/XCompose", config), fmt.tprintf("%s/.XCompose", home)}) {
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


layout_key :: proc(sym: x.KeySym) -> headless.Key {
	if sym >= .XK_F1 && sym <= .XK_F24 do return headless.Key(int(headless.Key.F1) + int(sym) - int(x.KeySym.XK_F1))
	#partial switch sym {
	case .XK_Control_L, .XK_Control_R:
		return .Ctrl
	case .XK_Shift_L, .XK_Shift_R:
		return .Shift
	case .XK_Alt_L, .XK_Alt_R:
		return .Alt
	case .XK_Super_L, .XK_Super_R, .XK_Meta_L, .XK_Meta_R:
		return .Command
	case .XK_Escape:
		return .Escape
	case .XK_Return, .XK_KP_Enter:
		return .Enter
	case .XK_space, .XK_KP_Space:
		return .Space
	case .XK_BackSpace:
		return .Backspace
	case .XK_Delete, .XK_KP_Delete:
		return .Delete
	case .XK_Insert, .XK_KP_Insert:
		return .Insert
	case .XK_Tab, .XK_KP_Tab, .XK_ISO_Left_Tab:
		return .Tab
	case .XK_Up, .XK_KP_Up:
		return .Up
	case .XK_Down, .XK_KP_Down:
		return .Down
	case .XK_Left, .XK_KP_Left:
		return .Left
	case .XK_Right, .XK_KP_Right:
		return .Right
	case .XK_Home, .XK_KP_Home:
		return .Home
	case .XK_End, .XK_KP_End:
		return .End
	case .XK_Page_Up, .XK_KP_Page_Up:
		return .Page_Up
	case .XK_Page_Down, .XK_KP_Page_Down:
		return .Page_Down
	case .XK_KP_Add:
		return .Plus
	case .XK_KP_Subtract:
		return .Minus
	case .XK_KP_0:
		return .Num0
	}
	return character_key(rune(sym))
}

desktop_key :: proc(
	win: ^Window,
	sym: x.KeySym,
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

wayland_key :: proc(win: ^Window, code: u32, down: bool) {
	k := &win.native.keyboard
	sym, several := keys.key_symbol(&k.layout, code + 8, k.mods, k.group)
	// Shortcuts are Latin letters. Where the key has another alphabet now, take the
	// letter that it has in one of the user's other languages.
	pressed := x.KeySym(sym)
	for group := 0; layout_key(pressed) == .None && group < k.layout.count; group += 1 {
		other, _ := keys.key_symbol(&k.layout, code + 8, {}, group)
		pressed = x.KeySym(other)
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
