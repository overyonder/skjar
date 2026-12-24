package keys

import "core:encoding/endian"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

/*
Several keys in a row that make one text, such as an accent and a letter. In
the table, all that start with the same key are together:

	key, two bytes; how long the rest is, four bytes; then for each sequence
	shared << 4 | own, own keys, how long the text is, the text

`shared` is how many keys after the first are the same as in the one before.
*/
Sequence_Key :: distinct u16
LONGEST      :: 15

// Made by make/main.odin from libX11's table. Some languages have their own
// ideas about a few of them.
@(private = "file", rodata)
common := #load("compose.bin")

@(private = "file", rodata)
local := [?]struct {locale: string, table: []u8} {
	{"am", #load("compose_am.bin")},
	{"cs", #load("compose_cs.bin")},
	{"el", #load("compose_el.bin")},
	{"fi", #load("compose_fi.bin")},
	{"pt_BR", #load("compose_pt_BR.bin")},
	{"pt", #load("compose_pt.bin")},
	{"sr", #load("compose_sr.bin")},
}

// A character counts as itself, whichever way the layout spells it.
sequence_key :: proc(s: Symbol) -> Sequence_Key {
	ch := character(s)
	return Sequence_Key(ch != 0 ? u32(ch) : u32(s))
}

Found :: enum {
	Nothing,
	More, // A longer one starts like this.
	Text,
}

find_sequence :: proc(typed: []Sequence_Key, locale: string, own: []u8 = nil) -> (found: Found, text: string) {
	tables := [3][]u8{own, nil, common}
	for l in local do if tables[1] == nil && strings.has_prefix(locale, l.locale) do tables[1] = l.table
	for table in tables {
		f, t := look_through(table, typed)
		if f == .Text && found == .Nothing do return f, t
		if f != .Nothing do found = .More
	}
	return
}

@(private = "file")
look_through :: proc(table: []u8, typed: []Sequence_Key) -> (found: Found, text: string) {
	for at := 0; at < len(table); {
		size := int(endian.unchecked_get_u32le(table[at + 2:]))
		at += 6
		if key_at(table, at - 6) == typed[0] {
			f, t := look_in_section(table[at:][:size], typed[1:])
			if f == .Text do return f, t
			if f == .More do found = .More
		}
		at += size
	}
	return
}

@(private = "file")
key_at :: proc(table: []u8, at: int) -> Sequence_Key {
	return Sequence_Key(endian.unchecked_get_u16le(table[at:]))
}

@(private = "file")
look_in_section :: proc(section: []u8, rest: []Sequence_Key) -> (found: Found, text: string) {
	same := 0
	for at := 0; at < len(section); {
		shared, own := int(section[at] >> 4), int(section[at] & 15)
		at += 1
		same = min(same, shared)
		for i in shared ..< shared + own {
			if same == i && i < len(rest) && rest[i] == key_at(section, at) do same += 1
			at += 2
		}
		size := int(section[at])
		if same == len(rest) {
			if shared + own == same do return .Text, string(section[at + 1:][:size])
			found = .More
		}
		at += 1 + size
	}
	return
}

// --- Compose files --------------------------------------------

Sequence :: struct {
	keys:  [LONGEST]Sequence_Key,
	count: int,
	text:  string,
}

// Read the lines of a Compose file. `more` gets the files that it includes.
read_sequences :: proc(file: string, list: ^[dynamic]Sequence, more: ^[dynamic]string) {
	lines := file
	next: for line in strings.split_lines_iterator(&lines) {
		rest := strings.trim_space(line)
		if strings.has_prefix(rest, "include") {
			name := rest[len("include"):]
			first, last := strings.index_byte(name, '"'), strings.last_index_byte(name, '"')
			if first >= 0 && last > first do append(more, name[first + 1:last])
			continue
		}
		s: Sequence
		for strings.has_prefix(rest, "<") {
			end := strings.index_byte(rest, '>')
			if end < 0 || s.count == LONGEST do continue next
			symbol := symbol_named(rest[1:end])
			if symbol == UNKNOWN || symbol > UNICODE + 0xffff do continue next
			s.keys[s.count] = sequence_key(symbol)
			s.count += 1
			rest = strings.trim_left_space(rest[end + 1:])
		}
		if s.count == 0 || !strings.has_prefix(rest, ":") do continue
		rest = strings.trim_left_space(rest[1:])
		if strings.has_prefix(rest, "\"") {
			text := strings.builder_make(context.temp_allocator)
			for i := 1; i < len(rest) && rest[i] != '"'; i += 1 {
				c := rest[i]
				if c == '\\' && i + 1 < len(rest) {
					i += 1
					c = rest[i]
					base := 8
					if c == 'x' || c == 'X' {
						base = 16
						i += 1
					}
					digits := i
					for digits < len(rest) && digits < i + (base == 8 ? 3 : 2) && is_digit(rest[digits], base) do digits += 1
					if digits > i {
						value, _ := strconv.parse_uint(rest[i:digits], base)
						c = u8(value)
						i = digits - 1
					}
				}
				strings.write_byte(&text, c)
			}
			s.text = strings.to_string(text)
		} else {
			end := strings.index_any(rest, " \t#")
			ch := character(symbol_named(end < 0 ? rest : rest[:end]))
			bytes, size := utf8.encode_rune(ch)
			if ch >= 32 do s.text = strings.clone(string(bytes[:size]), context.temp_allocator)
		}
		if s.text != "" && len(s.text) < 256 do append(list, s)
	}
}

@(private = "file")
is_digit :: proc(c: u8, base: int) -> bool {
	switch c {
	case '0' ..= '7': return true
	case '8', '9', 'a' ..= 'f', 'A' ..= 'F': return base == 16
	}
	return false
}

// Put sequences in the table's form. Sorted ones take less room.
write_sequences :: proc(list: []Sequence, out: ^[dynamic]u8) {
	before: []Sequence_Key
	section := 0
	for &s in list {
		if before == nil || before[0] != s.keys[0] {
			section = len(out)
			append(out, u8(s.keys[0]), u8(s.keys[0] >> 8), 0, 0, 0, 0)
			before = s.keys[:1]
		}
		shared := 1
		for shared < min(s.count, len(before)) && s.keys[shared] == before[shared] do shared += 1
		append(out, u8((shared - 1) << 4 | (s.count - shared)))
		for key in s.keys[shared:s.count] do append(out, u8(key), u8(key >> 8))
		append(out, u8(len(s.text)))
		append(out, s.text)
		endian.unchecked_put_u32le(out[section + 2:], u32(len(out) - section - 6))
		before = s.keys[:s.count]
	}
}
