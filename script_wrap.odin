package skjar

import "core:strings"

// Bytes always index the original text. Copy just the logical
// break opportunities before reshaping the visible fragments.
@(private)
Boundary :: struct {
	byte: i32,
	x:    f32,
}

@(private = "file")
breaks :: proc(s: ^Script, font: ^Font, text: string) -> []Boundary {
	shape_line(s, font, text)
	clear(&s.stops)
	for c in s.cells {
		if .Mark in c.flags || .Skip in c.flags do continue
		append(&s.stops, Boundary{c.byte, c.width})
	}
	return s.stops[:]
}

@(private)
script_suffix :: proc(
	s: ^Script, font: ^Font, text: string, width: f32,
) -> (part: string, used: f32) {
	items := breaks(s, font, text)
	i := len(items)
	for i > 0 && used + items[i-1].x <= width {
		i -= 1
		used += items[i].x
	}
	for i < len(items) {
		part = text[items[i].byte:]
		used = measure_line(font, part)
		if used <= width do return
		i += 1
	}
	return "", 0
}

@(private)
wrap_script :: proc(
	ctx: ^Context, s: ^Script, font: ^Font,
	value: string, width: f32, words: bool,
) {
	rest := value
	for len(rest) > 0 {
		text, _ := strings.split_iterator(&rest, "\n")
		items := breaks(s, font, text)
		if len(items) == 0 {
			append(&ctx.lines, text)
			continue
		}
		for start := 0; start < len(items); {
			at := items[start].byte
			if start == 0 do at = 0
			end, space := start, -1
			used: f32
			for end < len(items) {
				item := items[end]
				if words && end > start && text[item.byte] == ' ' {
					space = end
				}
				if end > start && used + item.x > width do break
				used += item.x
				end += 1
			}
			next := end
			if end < len(items) && space > start {
				end, next = space, space+1
			}
			// A cut through a joined word changes its final
			// shape. Never break a ligature or a combining mark.
			for {
				stop := i32(len(text))
				if end < len(items) do stop = items[end].byte
				line := text[at:stop]
				if end == start+1 || measure_line(font, line) <= width {
					append(&ctx.lines, line)
					break
				}
				end -= 1
				next = end
			}
			start = next
		}
	}
}
