// From skjar/bidi, run odin run generate -- /path/to/ucd
// with https://www.unicode.org/Public/18.0.0/ucd/UCD.zip
// unpacked there. No text tables are parsed at startup.
package main

import "../ucd"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"

hex :: proc(s: string) -> int {
	n, ok := strconv.parse_uint(strings.trim_space(s), 16)
	assert(ok && n <= 0x10ffff, s)
	return int(n)
}

part :: proc(raw: ^string, sep := ";") -> string {
	v, _ := strings.split_iterator(raw, sep)
	return strings.trim_space(v)
}

property :: proc(name: string) -> ucd.Class {
	switch name {
	case "Left_To_Right":      return .L
	case "Right_To_Left":      return .R
	case "Arabic_Letter":      return .AL
	case "European_Terminator": return .ET
	}
	c, ok := reflect.enum_from_name(ucd.Class, name)
	assert(ok)
	return c
}

main :: proc() {
	if len(os.args) != 2 do panic("Expected the UCD directory")
	table := make([]ucd.Properties, 0x110000)
	defer delete(table)
	mirrors: [dynamic]u32le
	defer delete(mirrors)
	pairs: [dynamic]u64
	defer delete(pairs)
	files := [?]string {
		"extracted/DerivedBidiClass.txt",
		"extracted/DerivedJoiningType.txt",
		"BidiBrackets.txt",
		"BidiMirroring.txt",
	}
	for path, source in files {
		file := fmt.tprintf("%s/%s", os.args[1], path)
		bytes, err := os.read_entire_file(file, context.allocator)
		assert(err == nil)
		defer delete(bytes)
		text := string(bytes)
		for row in strings.split_lines_iterator(&text) {
			line := row
			if source == 0 {
				line = strings.trim_prefix(row, "# @missing:")
			}
			line = part(&line, "#")
			if line == "" do continue
			span := part(&line)
			start := hex(part(&span, ".."))
			end := span == "" ? start : hex(span)
			tag := part(&line)
			range := table[start:end + 1]
			switch source {
			case 0:
				kind := property(tag)
				for &p in range do p.kind = kind
			case 1:
				assert(tag != "")
				j, ok := reflect.enum_from_name(ucd.Join, tag)
				assert(ok)
				for &p in range do p.join = j
			case 2:
				assert(tag != "")
				k := part(&line)
				assert(k == "o" || k == "c")
				range[0].bracket = k == "o" ? .Open : .Close
			case 3:
				range[0].mirrored = true
				append(&pairs, u64(start)<<32 | u64(hex(tag)))
			}
		}
	}
	// Each mirror is another entry in this same ordered list.
	assert(len(pairs) < 1<<ucd.SHIFT)
	slice.sort(pairs[:])
	for pair in pairs {
		key := pair<<32
		at, _ := slice.binary_search(pairs[:], key)
		assert(at < len(pairs) && pairs[at]>>32 == u64(u32(pair)))
		base := u32(pair>>32)<<ucd.SHIFT
		append(&mirrors, u32le(base | u32(at)))
	}
	ranges: [dynamic]u32le
	defer delete(ranges)
	for p, i in table {
		if i != 0 && table[i-1] == p do continue
		packed := u32(i<<ucd.SHIFT) | u32(transmute(u16)p)
		append(&ranges, u32le(packed))
	}
	assert(os.write_entire_file(
		"ranges.bin", mem.slice_to_bytes(ranges[:]),
	) == nil)
	assert(os.write_entire_file(
		"mirrors.bin", mem.slice_to_bytes(mirrors[:]),
	) == nil)
}
