// Makes the tables beside this folder from X11's own lists:
//
//	odin run platform/keys/make -- keysymdef.h share/X11/locale platform/keys
//
// The first run needs an empty symbols.bin and compose*.bin.
package main

import ".."
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

main :: proc() {
	context.allocator = context.temp_allocator
	if len(os.args) != 4 {
		fmt.eprintln("Give keysymdef.h, the locale folder and where the tables go.")
		os.exit(1)
	}
	symbols(os.args[1], os.args[3])
	// The names come from the table that the program was built with.
	if keys.symbol_named("Multi_key") != keys.MULTI_KEY {
		fmt.println("The names are ready. Run it again for the sequences.")
		return
	}
	common := sequences(os.args[2], "en_US.UTF-8")
	save(os.args[3], "compose.bin", common[:])
	known: map[string]string
	for &s in common do known[spelled(&s)] = s.text
	for language in ([?][2]string{{"am", "am_ET"}, {"cs", "cs_CZ"}, {"el", "el_GR"}, {"fi", "fi_FI"}, {"pt_BR", "pt_BR"}, {"pt", "pt_PT"}, {"sr", "sr_RS"}}) {
		all := sequences(os.args[2], fmt.tprintf("%s.UTF-8", language[1]))
		others: [dynamic]keys.Sequence
		for &s in all do if known[spelled(&s)] != s.text do append(&others, s)
		save(os.args[3], fmt.tprintf("compose_%s.bin", language[0]), others[:])
	}
}

spelled :: proc(s: ^keys.Sequence) -> string {
	return string(slice.to_bytes(s.keys[:s.count]))
}

write :: proc(folder, name: string, bytes: []u8) {
	path := fmt.tprintf("%s/%s", folder, name)
	if problem := os.write_entire_file(path, bytes); problem != nil {
		fmt.eprintln("Cannot write", path, problem)
		os.exit(1)
	}
	fmt.println(name, len(bytes))
}

read :: proc(path: string) -> string {
	bytes, problem := os.read_entire_file(path, context.temp_allocator)
	if problem != nil {
		fmt.eprintln("Cannot read", path, problem)
		os.exit(1)
	}
	return string(bytes)
}

symbols :: proc(header, folder: string) {
	Name :: struct {
		name:         string,
		number, char: u16,
	}
	list: [dynamic]Name
	text := read(header)
	for line in strings.split_lines_iterator(&text) {
		if !strings.has_prefix(line, "#define XK_") do continue
		words := strings.fields(line)
		number, ok := strconv.parse_uint(words[2])
		if !ok || number > keys.UNICODE + 0xffff || number == uint(keys.UNKNOWN) do continue
		n := Name{name = words[1][3:]}
		if len(n.name) == 1 do continue
		if at := strings.index(line, "U+"); at >= 0 {
			char, _ := strconv.parse_uint(line[at + 2:][:4], 16)
			n.char = u16(char)
			// Unicode has replaced the angle brackets that the header names.
			if char == 0x2329 || char == 0x232a do n.char += 0x27e8 - 0x2329
		}
		if number >= keys.UNICODE do n.char = u16(number - keys.UNICODE)
		else do n.number = u16(number)
		append(&list, n)
	}
	slice.sort_by(list[:], proc(a, b: Name) -> bool {return a.name < b.name})
	names: [dynamic]u8
	starts: [dynamic]u16
	for n in list {
		append(&starts, u16(len(names)))
		append(&names, u8(len(n.name)))
		append(&names, n.name)
	}
	if len(names) % 2 != 0 do append(&names, 0)
	out: [dynamic]u16
	append(&out, u16(len(list)))
	for n in list do append(&out, n.number)
	for n in list do append(&out, n.char)
	append(&out, ..starts[:])
	bytes: [dynamic]u8
	append(&bytes, ..slice.to_bytes(out[:]))
	append(&bytes, ..names[:])
	write(folder, "symbols.bin", bytes[:])
}

// A file goes before those that it includes. Two of its lines can only meet
// where X11 has two numbers for one character, and the plain one is first.
sequences :: proc(root, locale: string) -> (list: [dynamic]keys.Sequence) {
	own: [dynamic]keys.Sequence
	more: [dynamic]string
	keys.read_sequences(read(fmt.tprintf("%s/%s/Compose", root, locale)), &own, &more)
	for path in more {
		parts := strings.split(path, "/")
		append(&own, ..sequences(root, parts[len(parts) - 2])[:])
	}
	seen: map[string]bool
	for &s in own {
		if spelled(&s) in seen do continue
		seen[strings.clone(spelled(&s))] = true
		append(&list, s)
	}
	slice.sort_by(list[:], proc(a, b: keys.Sequence) -> bool {
		a, b := a, b
		return less(a.keys[:a.count], b.keys[:b.count])
	})
	return
}

less :: proc(a, b: []keys.Sequence_Key) -> bool {
	for i in 0 ..< min(len(a), len(b)) do if a[i] != b[i] do return a[i] < b[i]
	return len(a) < len(b)
}

save :: proc(folder, name: string, list: []keys.Sequence) {
	out: [dynamic]u8
	keys.write_sequences(list, &out)
	write(folder, name, out[:])
	fmt.println("  ", len(list), "sequences")
}
