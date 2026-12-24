#+test
#+build linux
package keys

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import "core:unicode/utf8"

// xkbcommon knows every layout that X11 has. Ours has to read each the same.
foreign import xkb "system:xkbcommon"
@(default_calling_convention = "c", link_prefix = "xkb_")
foreign xkb {
	context_new                          :: proc(flags: u32) -> rawptr ---
	context_unref                        :: proc(ctx: rawptr) ---
	context_num_include_paths            :: proc(ctx: rawptr) -> u32 ---
	context_include_path_get             :: proc(ctx: rawptr, i: u32) -> cstring ---
	keymap_new_from_names                :: proc(ctx: rawptr, names: ^[5]cstring, flags: u32) -> rawptr ---
	keymap_new_from_string               :: proc(ctx: rawptr, text: cstring, format, flags: u32) -> rawptr ---
	keymap_get_as_string                 :: proc(keymap: rawptr, format: u32) -> cstring ---
	keymap_num_layouts                   :: proc(keymap: rawptr) -> u32 ---
	keymap_max_keycode                   :: proc(keymap: rawptr) -> u32 ---
	keymap_unref                         :: proc(keymap: rawptr) ---
	state_new                            :: proc(keymap: rawptr) -> rawptr ---
	state_unref                          :: proc(state: rawptr) ---
	state_update_mask                    :: proc(state: rawptr, depressed, latched, locked, down_group, latch_group, group: u32) -> u32 ---
	state_key_get_one_sym                :: proc(state: rawptr, key: u32) -> u32 ---
	state_key_get_utf8                   :: proc(state: rawptr, key: u32, buf: [^]u8, size: uint) -> i32 ---
	keysym_from_name                     :: proc(name: cstring, flags: u32) -> u32 ---
	keysym_to_utf32                      :: proc(sym: u32) -> rune ---
	compose_table_new_from_locale        :: proc(ctx: rawptr, name: cstring, flags: u32) -> rawptr ---
	compose_table_unref                  :: proc(table: rawptr) ---
	compose_table_iterator_new           :: proc(table: rawptr) -> rawptr ---
	compose_table_iterator_free          :: proc(it: rawptr) ---
	compose_table_iterator_next          :: proc(it: rawptr) -> rawptr ---
	compose_table_entry_sequence         :: proc(entry: rawptr, count: ^uint) -> [^]Symbol ---
	compose_table_entry_utf8             :: proc(entry: rawptr) -> cstring ---
}

// A character is the same however it's numbered.
@(private = "file")
plain :: proc(s: Symbol) -> Symbol {
	ch := keysym_to_utf32(u32(s))
	return ch >= 32 && ch != 127 ? Symbol(UNICODE + ch) : s
}

@(private = "file")
layouts :: proc(ctx: rawptr) -> (list: [dynamic][2]string) {
	for i in 0 ..< context_num_include_paths(ctx) {
		bytes, problem := os.read_entire_file(fmt.tprintf("%s/rules/evdev.lst", context_include_path_get(ctx, i)), context.temp_allocator)
		if problem != nil do continue
		text, section := string(bytes), ""
		for line in strings.split_lines_iterator(&text) {
			if strings.has_prefix(line, "!") {
				section = strings.trim_space(line[1:])
				continue
			}
			words := strings.fields(line, context.temp_allocator)
			if len(words) < 2 do continue
			if section == "layout" do append(&list, [2]string{words[0], ""})
			if section == "variant" do append(&list, [2]string{strings.trim_suffix(words[1], ":"), words[0]})
		}
		return
	}
	return
}

@(test)
every_layout_reads_the_same :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	ctx := context_new(0)
	list := layouts(ctx)
	testing.expect(t, len(list) > 400, "Cannot find the list of layouts.")
	append(&list, [2]string{"us,ru,de,fr", ",,neo,bepo"}, [2]string{"gr,us,il", "polytonic,intl,"}, [2]string{"us,cz", ",qwerty"})
	for name in ([?]string{"approximate", "leftanglebracket", "Greek_alpha", "KP_7", "EuroSign", "U20BD", "0x10020bd", "7", "a"}) {
		testing.expect_value(t, plain(symbol_named(name)), plain(Symbol(keysym_from_name(strings.clone_to_cstring(name), 0))))
	}
	for s in Symbol(0x20) ..= 0xffff {
		if ch := keysym_to_utf32(u32(s)); ch >= 32 && ch != 127 || character(s) >= 32 do testing.expectf(t, character(s) == ch, "%x is %r, not %r", u32(s), character(s), ch)
	}
	ours, theirs: time.Duration
	told: map[[2]Symbol]bool
	wrong, presses := 0, 0
	for names, n in list {
		options := cstring(n % 3 == 0 ? "" : n % 3 == 1 ? "lv3:caps_switch,compose:menu,grp:alt_shift_toggle" : "lv5:rctrl_switch,caps:shiftlock,numpad:mac")
		rmlvo := [5]cstring{nil, nil, strings.clone_to_cstring(names[0]), strings.clone_to_cstring(names[1]), options}
		made := keymap_new_from_names(ctx, &rmlvo, 0)
		if made == nil do continue
		text := keymap_get_as_string(made, 1)
		start := time.tick_now()
		theirs_map := keymap_new_from_string(ctx, text, 1, 0)
		theirs += time.tick_since(start)
		k: Keymap
		start = time.tick_now()
		ok := read_keymap(&k, string(text))
		ours += time.tick_since(start)
		if !testing.expectf(t, ok, "%v: cannot read it", names) do continue
		state := state_new(theirs_map)
		// The keys after these are for playing music and such, in every layout alike.
		last := n == 0 ? keymap_max_keycode(theirs_map) : 255
		for group in 0 ..< int(keymap_num_layouts(theirs_map)) do for mods in u32(0) ..< 256 {
			state_update_mask(state, mods, 0, 0, 0, 0, u32(group))
			for code in 8 ..= last {
				want := Symbol(state_key_get_one_sym(state, code))
				got, several := key_symbol(&k, code, transmute(Modifiers)mods, group)
				presses += 1
				same := plain(want) == plain(got) || want >= 0x1008_0000 && got == UNKNOWN || character(want) == 0 && got == UNKNOWN
				a, b: [64]u8
				size := 0
				if same && CONTROL & transmute(Modifiers)mods == {} {
					state_key_get_utf8(state, code, raw_data(b[:]), len(b))
					if several == nil do several = {got}
					for s in several do if ch := character(s); ch >= 32 {
						bytes, count := utf8.encode_rune(ch)
						size += copy(a[size:], bytes[:count])
					}
					same = b[0] < 32 && size == 0 || b[0] == 127 && size == 0 || string(cstring(&a[0])) == string(cstring(&b[0]))
				}
				if same do continue
				wrong += 1
				pair := [2]Symbol{want, got}
				if pair in told do continue
				told[pair] = true
				if len(told) <= 40 do fmt.printfln("%v %v group %d key %d %v: %x %q, not %x %q", names, options, group, code, transmute(Modifiers)mods, u32(got), cstring(&a[0]), u32(want), cstring(&b[0]))
			}
		}
		state_unref(state)
		keymap_unref(theirs_map)
		keymap_unref(made)
		delete_keymap(&k)
	}
	fmt.println(len(list), "layouts,", presses, "presses,", wrong, "differ. Reading them took", ours, "and xkbcommon", theirs)
	testing.expect_value(t, wrong, 0)
	context_unref(ctx)
}

@(test)
every_sequence_gives_the_same :: proc(t: ^testing.T) {
	// The user's own Compose file is none of its business.
	for name in ([?]cstring{"HOME", "XDG_CONFIG_HOME"}) do posix.setenv(name, "/nonexistent", true)
	posix.unsetenv("XCOMPOSEFILE")
	ctx := context_new(0)
	defer context_unref(ctx)
	wrong, total := 0, 0
	for locale in ([?]string{"en_US.UTF-8", "am_ET.UTF-8", "cs_CZ.UTF-8", "el_GR.UTF-8", "fi_FI.UTF-8", "pt_BR.UTF-8", "pt_PT.UTF-8", "sr_RS.UTF-8", "de_DE.UTF-8"}) {
		start := time.tick_now()
		table := compose_table_new_from_locale(ctx, strings.clone_to_cstring(locale, context.temp_allocator), 0)
		if !testing.expectf(t, table != nil, "No sequences for %s", locale) do continue
		loading := time.tick_since(start)
		it := compose_table_iterator_new(table)
		longest: time.Duration
		looks := 0
		for entry := compose_table_iterator_next(it); entry != nil; entry = compose_table_iterator_next(it) {
			count: uint
			list := compose_table_entry_sequence(entry, &count)
			typed: [LONGEST]Sequence_Key
			odd := false
			for i in 0 ..< count {
				typed[i] = sequence_key(list[i])
				odd |= list[i] > UNICODE + 0xffff || list[i] == 0x8c8
			}
			// No keyboard has musical notes, so we leave them out. And X11 has two
			// numbers for ∼, where we know only the character.
			if odd do continue
			want := string(compose_table_entry_utf8(entry))
			total += 1
			for n in 1 ..= int(count) {
				start = time.tick_now()
				found, text := find_sequence(typed[:n], locale)
				longest += time.tick_since(start)
				looks += 1
				if n < int(count) ? found == .More : found == .Text && text == want do continue
				wrong += 1
				if wrong < 40 do fmt.printfln("%s %x key %d: %v %q, not %q", locale, typed[:count], n, found, text, want)
				break
			}
		}
		fmt.println(locale, "loaded in", loading, "there, a look here takes", longest / time.Duration(looks))
		compose_table_iterator_free(it)
		compose_table_unref(table)
	}
	fmt.println(total, "sequences,", wrong, "differ")
	testing.expect_value(t, wrong, 0)
}
