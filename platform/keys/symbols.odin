// What a key means: the layout that a desktop hands out as text, and what
// accents and the Compose key make of several keys in a row.
package keys

import "core:strconv"
import "core:strings"

// A key's meaning, as X11 numbers it. Most characters are UNICODE + the
// character itself. The first 255 are Latin-1, and older ones have a number of
// their own.
Symbol :: distinct u32

NOTHING   :: Symbol(0)
UNICODE   :: 0x100_0000
// It has a name, but no character, and it isn't one of ours.
UNKNOWN   :: Symbol(0xff_ffff)
MULTI_KEY :: Symbol(0xff20)
DEAD_KEYS :: Symbol(0xfe50) // Grave, acute, circumflex and so on

// Made by make/main.odin: how many there are, then for each its number, its
// character and where its name starts. The names follow, in order.
@(private = "file", rodata)
table := #load("symbols.bin", []u16)

@(private = "file")
column :: proc(i: int) -> []u16 {
	return table[1 + i * int(table[0]):][:int(table[0])]
}

@(private = "file")
name_at :: proc(i: int) -> string {
	starts := column(2)
	names := ([^]u8)(raw_data(table[1 + 3 * len(starts):]))
	start, size := int(starts[i]), int(names[starts[i]])
	return string(names[start + 1:][:size])
}

symbol_named :: proc(name: string) -> Symbol {
	if len(name) == 1 do return Symbol(name[0])
	if strings.has_prefix(name, "0x") {
		value, ok := strconv.parse_uint(name[2:], 16)
		return ok ? Symbol(value) : UNKNOWN
	}
	low, high := 0, int(table[0])
	for low < high {
		mid := (low + high) / 2
		if name_at(mid) < name do low = mid + 1
		else do high = mid
	}
	if low < int(table[0]) && name_at(low) == name {
		number := column(0)[low]
		return number != 0 ? Symbol(number) : character_symbol(rune(column(1)[low]))
	}
	if len(name) > 4 && name[0] == 'U' {
		if value, ok := strconv.parse_uint(name[1:], 16); ok do return character_symbol(rune(value))
	}
	return name == "NoSymbol" ? NOTHING : UNKNOWN
}

character_symbol :: proc(ch: rune) -> Symbol {
	return ch < 0x100 ? Symbol(ch) : Symbol(UNICODE + ch)
}

// The character that a symbol stands for, or 0
character :: proc(s: Symbol) -> rune {
	switch s {
	case 0x20 ..= 0x7e, 0xa0 ..= 0xff:
		return rune(s)
	case UNICODE ..= UNICODE + 0x10_ffff:
		return rune(s - UNICODE)
	case 0x1008_1200 ..= 0x1008_120b: // A telephone's keys
		keypad := "0123456789*#"
		return rune(keypad[s - 0x1008_1200])
	case 0x100 ..= 0xffff:
		chars := column(1)
		for number, i in column(0) do if Symbol(number) == s && chars[i] != 0 do return rune(chars[i])
	}
	return 0
}

is_modifier :: proc(s: Symbol) -> bool {
	switch s {
	case 0xffe1 ..= 0xffee, 0xfe01 ..= 0xfe13, 0xff7e, 0xff7f:
		return true
	}
	return false
}
