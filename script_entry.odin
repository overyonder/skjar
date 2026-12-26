package skjar

import "headless"

// Each cluster owns a UTF-8 insertion point. Only a ligature
// of two letters admits a second one, halfway through its ink.
@(private)
stops :: proc(line: ^Script_Line, length: int) -> []Boundary {
	s := line.s
	clear(&s.stops)
	end := line.right ? line.width : 0
	prior := u8(line.right)
	ligature := false
	for c, i in s.cells {
		if .Mark in c.flags do continue
		if .Skip in c.flags {
			if ligature && c.id != 0 {
				a := s.stops[len(s.stops)-1].x
				append(&s.stops, Boundary{c.byte, (a+end)/2})
				ligature = false
			}
			continue
		}
		ligature = .Ligature in c.flags
		a, b := c.x, c.x+c.width
		level := s.chars[i].level
		if level&1 != 0 do a, b = b, a
		// At a boundary shared by two runs, prefer the
		// lower level, including the paragraph edges.
		if level > prior do a = end
		prior = level
		at := len(s.stops) == 0 ? i32(0) : c.byte
		append(&s.stops, Boundary{at, a})
		end = b
	}
	if prior > u8(line.right) do end = line.right ? 0 : line.width
	append(&s.stops, Boundary{i32(length), end})
	return s.stops[:]
}

@(private)
nearest_stop :: proc(items: []Boundary, x: f32) -> int {
	best := items[0]
	for p in items[1:] {
		if abs(x-p.x) < abs(x-best.x) do best = p
	}
	return int(best.byte)
}

@(private = "file")
insertion :: proc(
	items: []Boundary, c: ^headless.Caret, offset: int,
) -> f32 {
	key := i32(c.at-offset)
	current := items[len(items)-1]
	for p in items {
		if p.byte >= key {
			current = p
			break
		}
	}
	left, right := current, current
	for p in items {
		if p.x < current.x && (left == current || left.x < p.x) do left = p
		if p.x > current.x && (right == current || right.x > p.x) do right = p
	}
	c.visual = {i32(offset)+left.byte, i32(c.at)+1, i32(offset)+right.byte}
	return current.x
}

// The same origin drives drawing and pointer hits. A new line
// starts at its leading edge. Keep the view steady on a click.
@(private)
script_origin :: proc(line: ^Script_Line, width: f32, pan := f32(-1)) -> f32 {
	excess := line.width-max(width-2, 0)
	if excess > 0 && pan >= 0 do return -min(pan, excess)
	return line.right ? -excess : 0
}

@(private)
script_entry :: proc(
	ctx: ^Context, s: ^Script, font: ^Font, text: string,
	r: headless.Rect, c: ^headless.Caret, offset: int,
	active, caret, drag: bool,
) -> bool {
	line := shape_line(s, font, text)
	items := stops(&line, len(text))
	room := max(r.w-2, 0)
	pan := f32(-1)
	if caret && offset == c.first && c.visual[1] != 0 do pan = c.pan
	x := r.x + script_origin(&line, r.w, pan)
	pos := f32(0)
	if caret {
		c.rtl = line.right
		pos = insertion(items, c, offset)
	} else if drag {
		c.visual, c.rtl = {}, false
	}
	if drag && active {
		d := headless.drag(ctx, r, &c.dragging)
		if d.active {
			at := nearest_stop(items, d.x-x)
			headless.set_caret(c, offset+at, !d.started || ctx.input.shift_down)
			pos = insertion(items, c, offset)
			if d.x < r.x || d.x > r.x+r.w do ctx.animating = true
		}
	} else if drag {
		c.dragging = false
	}
	if caret {
		x = clamp(x, r.x-pos, r.x+room-pos)
		c.first, c.view_width, c.pan = offset, 0, max(0, r.x-x)
	}
	headless.push_clip(ctx, r.x, r.y, r.w, r.h)
	defer headless.pop_clip(ctx)
	y := r.y+r.h/2+5
	p := &ctx.theme.palette
	a, b := headless.selection(c)
	if active && a < b {
		for cell, i in s.cells {
			if cell.width == 0 do continue
			index := offset+int(cell.byte)
			width, left := cell.width, x+cell.x
			first := index >= a && index < b
			if .Ligature in cell.flags {
				j := i+1
				for j < len(s.cells) && (.Mark in s.cells[j].flags) do j += 1
				index = offset+int(s.cells[j].byte)
				second := index >= a && index < b
				if !first && !second do continue
				if first != second {
					width *= 0.5
					if first do left += width
				}
			} else if !first {
				continue
			}
			push_rect(ctx, left, y-14, width, 19, p[.Selection])
		}
	}
	paint_script(ctx, &line, x, y, p[.Text])
	if caret do push_rect(ctx, x+pos, y-13, 1, 17, p[.Accent])
	return line.width > room
}
