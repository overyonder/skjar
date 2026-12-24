package platform

import "core:os"
import "core:strconv"

// Messages and short texts without core:fmt, which would bring a table of all
// the types that it might meet into the program.
Word :: union {
	string,
	int,
}

// A line for the program's error output, with a space between the words
say :: proc(words: ..Word) {
	line: [256]u8
	used := 0
	for word, i in words {
		digits: [20]u8
		text := word_text(word, digits[:])
		if text == "" do continue
		if i > 0 do put_text(line[:], &used, " ")
		put_text(line[:], &used, text)
	}
	put_text(line[:], &used, "\n")
	os.write(os.stderr, line[:used])
}

// The words one after another in `buf`, as far as they fit
write_text :: proc(buf: []u8, words: ..Word) -> string {
	used := 0
	for word in words {
		digits: [20]u8
		used += copy(buf[used:], word_text(word, digits[:]))
	}
	return string(buf[:used])
}

@(private = "file")
word_text :: proc(word: Word, digits: []u8) -> string {
	switch w in word {
	case string:
		return w
	case int:
		return strconv.write_int(digits, i64(w), 10)
	}
	return ""
}

@(private = "file")
put_text :: proc(line: []u8, used: ^int, text: string) {
	rest := text
	for len(rest) > 0 {
		if used^ == len(line) {
			os.write(os.stderr, line)
			used^ = 0
		}
		size := copy(line[used^:], rest)
		used^ += size
		rest = rest[size:]
	}
}
