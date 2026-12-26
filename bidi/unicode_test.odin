#+test
package bidi

import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"
import "core:testing"

// Run against the unpacked UCD, including the cases with
// explicit levels and synthetic class sequences:
// odin test bidi -define:SKJAR_UCD=/path/to/ucd
UCD :: #config(SKJAR_UCD, "")

@(private)
number :: proc(s: string, base := 10) -> int {
	n, ok := strconv.parse_uint(strings.trim_space(s), base)
	assert(ok, s)
	return int(n)
}

@(private)
words :: proc(s: string, out: ^[dynamic]$T) {
	clear(out)
	rest := strings.trim_space(s)
	for token in strings.split_iterator(&rest, " ") {
		if token == "" do continue
		n := token == "x" ? REMOVED : number(token)
		append(out, T(n))
	}
}

@(private)
check_file :: proc(t: ^testing.T, name: string, chars: bool) {
	data, err := os.read_entire_file(
		fmt.tprintf("%s/%s", UCD, name), context.allocator,
	)
	assert(err == nil)
	defer delete(data)
	text := string(data)
	line: [dynamic]Character
	levels: [dynamic]u8
	reorder, order: [dynamic]i32
	defer delete(line)
	defer delete(levels)
	defer delete(reorder)
	defer delete(order)
	row_no, failures, tests := 0, 0, 0
	for row in strings.split_lines_iterator(&text) {
		row_no += 1
		if row == "" || row[0] == '#' do continue
		if row[0] == '@' {
			if strings.has_prefix(row, "@Levels:") {
				words(row[8:], &levels)
			} else if strings.has_prefix(row, "@Reorder:") {
				words(row[9:], &reorder)
			}
			continue
		}
		rest := row
		field, _ := strings.split_iterator(&rest, ";")
		clear(&line)
		for item in strings.split_iterator(&field, " ") {
			if item == "" do continue
			if chars {
				append(&line, character(rune(number(item, 16))))
			} else {
				k, ok := reflect.enum_from_name(Class, item)
				assert(ok)
				append(&line, Character{props = {kind = k}})
			}
		}
		base := -1
		mask := 0
		if chars {
			which, _ := strings.split_iterator(&rest, ";")
			para, _ := strings.split_iterator(&rest, ";")
			lvls, _ := strings.split_iterator(&rest, ";")
			mask = 1 << uint((number(which)+1)%3)
			base = number(para)
			words(lvls, &levels)
			words(rest, &reorder)
		} else {
			mask = number(rest, 16)
		}
		assert(len(levels) == len(line))
		resize(&order, len(line))
		modes := [3]Direction{.Auto, .Left, .Right}
		for mode, bit in modes {
			if mask & (1<<uint(bit)) == 0 do continue
			tests += 1
			n, b := resolve(line[:], order[:], mode)
			ok := base == -1 || base == int(b)
			ok &&= n == len(reorder)
			for c, i in line do ok &&= c.level == levels[i]
			for j, i in reorder do ok &&= order[i] == j
			if ok do continue
			failures += 1
			if failures <= 5 {
				fmt.println(name, row_no, mode, row)
				fmt.print("Levels: ")
				for c in line do fmt.print(c.level, " ")
				fmt.println("order", order[:n], "base", b)
				fmt.println("want", levels[:], reorder[:])
			}
		}
	}
	fmt.println(name, tests, "tests,", failures, "failed")
	testing.expect(t, tests > 0 && failures == 0)
}

when UCD != "" {
	@(test)
	unicode_direction :: proc(t: ^testing.T) {
		check_file(t, "BidiCharacterTest.txt", true)
		check_file(t, "BidiTest.txt", false)
	}
}
