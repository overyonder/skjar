#+private
package platform

import "../headless"
import "core:c/libc"
import "core:sync"
import "core:sys/linux"
import "core:unicode/utf8"
import x "vendor:x11/xlib"

// Wayland supplies an XKB map for the seat. Keep the layout, groups,
// modifier state and compose sequence with the owning connection.
Keyboard :: struct {
	state, compose: rawptr,
	preview:        [dynamic]u8,
}

foreign import xkb "system:xkbcommon"
@(default_calling_convention = "c", link_prefix = "xkb_")
foreign xkb {
	context_new                   :: proc(flags: u32) -> rawptr ---
	context_unref                 :: proc(ctx: rawptr) ---
	keymap_new_from_string        :: proc(ctx: rawptr, map_text: cstring, format, flags: u32) -> rawptr ---
	keymap_unref                  :: proc(keymap: rawptr) ---
	state_new                     :: proc(keymap: rawptr) -> rawptr ---
	state_unref                   :: proc(state: rawptr) ---
	state_update_mask             :: proc(state: rawptr, depressed, latched, locked, down_group, latch_group, group: u32) -> u32 ---
	state_mod_name_is_active      :: proc(state: rawptr, name: cstring, mask: u32) -> i32 ---
	keysym_to_utf32               :: proc(sym: u32) -> u32 ---
	state_key_get_one_sym         :: proc(state: rawptr, key: u32) -> u32 ---
	state_key_get_utf8            :: proc(state: rawptr, key: u32, buf: [^]u8, size: uint) -> i32 ---
	compose_table_new_from_locale :: proc(ctx: rawptr, name: cstring, flags: u32) -> rawptr ---
	compose_table_unref           :: proc(table: rawptr) ---
	compose_state_new             :: proc(table: rawptr, flags: u32) -> rawptr ---
	compose_state_unref           :: proc(state: rawptr) ---
	compose_state_feed            :: proc(state: rawptr, symbol: u32) -> i32 ---
	compose_state_get_status      :: proc(state: rawptr) -> i32 ---
	compose_state_get_utf8        :: proc(state: rawptr, buf: [^]u8, size: uint) -> i32 ---
	compose_state_reset           :: proc(state: rawptr) ---
}

close_keyboard :: proc(k: ^Keyboard) {
	if k.compose != nil do compose_state_unref(k.compose)
	if k.state != nil do state_unref(k.state)
	delete(k.preview)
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

	ctx := context_new(0)
	if ctx == nil do return false
	defer context_unref(ctx)
	keys := keymap_new_from_string(ctx, cstring(ptr), format, 0)
	if keys == nil do return false
	defer keymap_unref(keys)
	state := state_new(keys)
	if state == nil do return false
	close_keyboard(k)
	k.state = state
	locale := libc.getenv("LC_ALL")
	if len(locale) == 0 do locale = libc.getenv("LC_CTYPE")
	if len(locale) == 0 do locale = libc.getenv("LANG")
	if len(locale) == 0 do locale = "C"
	table := compose_table_new_from_locale(ctx, locale, 0)
	if table != nil {
		k.compose = compose_state_new(table, 0)
		compose_table_unref(table)
	}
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

// When no input method takes a key, XKB can still compose it locally.
// Dead symbols have no Unicode value until the next key is pressed.
preview_key :: proc(win: ^Window, sym: u32) {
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
	ch := rune(keysym_to_utf32(sym))
	first := u32(x.KeySym.XK_dead_grave)
	if sym >= first && sym - first < len(accents) do ch = accents[sym - first]
	if ch < 32 || ch == 127 do return
	buf := &win.native.keyboard.preview
	bytes, count := utf8.encode_rune(ch)
	append(buf, ..bytes[:count])
	composition(win, string(buf^[:]))
}

reset_compose :: proc(win: ^Window) {
	k := &win.native.keyboard
	if k.compose != nil do compose_state_reset(k.compose)
	if len(k.preview) > 0 {
		clear(&k.preview)
		composition(win, "")
	}
}

wayland_key :: proc(win: ^Window, code: u32, down: bool) {
	k := &win.native.keyboard
	if k.state == nil do return
	key := code + 8
	sym := state_key_get_one_sym(k.state, key)
	if !desktop_key(win, x.KeySym(sym), down) do return

	bytes: [128]u8
	if k.compose != nil &&
	   compose_state_feed(k.compose, sym) == 1 {
		switch compose_state_get_status(k.compose) {
		case 1:
			preview_key(win, sym)
			return
		case 2:
			n := compose_state_get_utf8(
				k.compose,
				raw_data(bytes[:]),
				len(bytes),
			)
			reset_compose(win)
			if n > 0 && n < len(bytes) do commit_text(win, string(bytes[:n]))
			return
		case 3:
			reset_compose(win)
			return
		}
	}
	n := state_key_get_utf8(
		k.state,
		key,
		raw_data(bytes[:]),
		len(bytes),
	)
	if n > 0 && n < len(bytes) && bytes[0] >= 32 && bytes[0] != 127 do commit_text(win, string(bytes[:n]))
}
