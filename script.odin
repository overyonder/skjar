package skjar

import "base:intrinsics"
import "bidi"
import "bidi/ucd"
import "core:math"
import "gpu"
import "headless"

// The shaper borrows the installed face. All working arrays
// belong to that face and grow only at a new high water mark.
@(private)
Script_Cell :: struct {
	byte:    i32, // UTF-8 offset in the original string
	x, y:    f32, // Visual origin relative to the baseline
	width:   f32, // Logical advance including tracking
	id:      u16, // Shaped glyph, zero uses the ordinary font
	form:    u8,  // Joined to the previous and/or next letter
	flags:   bit_set[enum u8 {
		Skip,
		Mark,
		Ligature,
	}; u8],
}

@(private)
Script_Line :: struct {
	s:      ^Script,
	face:   ^Font,
	order:  []i32,
	width:  f32,
	scale:  f32,
	right:  bool,
}

@(private)
uses_script :: #force_inline proc(c: rune) -> bool {
	return (c >= 0x0590 && c < 0x0900) ||
	       (c >= 0xFB1D && c <= 0xFDFF) ||
	       (c >= 0xFE70 && c <= 0xFEFF) ||
	       (c >= 0x10800 && c < 0x11000) ||
	       (c >= 0x1E800 && c < 0x1F000) ||
	       c == 0x200E || c == 0x200F ||
	       (c >= 0x202A && c <= 0x202E) ||
	       (c >= 0x2066 && c <= 0x2069)
}

@(private)
script_face :: #force_inline proc(font: ^Font) -> ^Script {
	if font == nil do return nil
	if font.script != nil do return font.script
	if font.fallback != nil do return font.fallback.script
	return nil
}

// An ASCII prefix takes one flag check per eight bytes.
// Only a string that needs bidi reaches Unicode lookups.
@(private)
script_of :: proc(font: ^Font, value: string) -> ^Script {
	if len(value) < 2 do return nil
	s := script_face(font)
	if s == nil do return nil
	i := 0
	for i+8 <= len(value) {
		p := (^u64)(raw_data(value[i:]))
		if intrinsics.unaligned_load(p)&0x8080808080808080 != 0 {
			break
		}
		i += 8
	}
	// The lowest code point in uses_script is U+0590. Skip
	// the remaining ASCII and Latin bytes without decoding them.
	for i < len(value) && value[i] < 0xD6 do i += 1
	for c in value[i:] {
		if uses_script(c) do return s
	}
	return nil
}

@(private = "file")
invisible :: proc(c: bidi.Character) -> bool {
	return c.level == bidi.REMOVED || c.code == 0x061C ||
	       c.code == 0x200E || c.code == 0x200F ||
	       (c.code >= 0x2066 && c.code <= 0x2069)
}

// Arabic joining is logical. Transparent vowels do not
// interrupt a connection, but ZWNJ does. ZWJ joins both ways.
@(private = "file")
connect :: proc(s: ^Script) {
	prev := -1
	for c, i in s.chars {
		cell := &s.cells[i]
		if invisible(c) do cell.flags += {.Skip}
		if c.props.kind == .NSM do cell.flags += {.Mark}
		if c.code >= SCRIPT_START && c.code < SCRIPT_END {
			cell.id = s.forms[c.code-SCRIPT_START][0]
		}
		if c.props.join == .T do continue
		if prev >= 0 && c.props.join in (bit_set[ucd.Join]{.D, .R, .C}) {
			left := s.chars[prev]
			if left.props.join in (bit_set[ucd.Join]{.D, .L, .C}) &&
			   (left.level == c.level ||
			    left.code == 0x200D || c.code == 0x200D) {
				s.cells[prev].form |= 2
				cell.form |= 1
			}
		}
		prev = i
	}
	order_marks(s)
	base, mark := -1, -1
	for c, i in s.chars {
		cell := &s.cells[i]
		if .Skip in cell.flags {
			if .Mark not_in cell.flags do base, mark = -1, -1
			continue
		}
		if .Mark in cell.flags {
			if mark >= 0 && combine(s, mark, i) do continue
			mark = i
		} else {
			mark = -1
			// Compose alef with hamza and yod with hiriq
			// before choosing initial or final forms.
			if i+1 < len(s.cells) && .Mark in s.cells[i+1].flags {
				combine(s, i, i+1)
			}
			if cell.id != 0 && cell.form != 0 {
				if cell.id == s.forms[c.code-SCRIPT_START][0] {
					cell.id = s.forms[c.code-SCRIPT_START][cell.form]
				} else {
					for forms in s.forms {
						if forms[0] == cell.id {
							cell.id = forms[cell.form]
							break
						}
					}
				}
			}
			if base >= 0 && cell.form&1 != 0 &&
			   combine(s, base, i) {
				s.cells[base].flags += {.Ligature}
				continue
			}
			base = i
		}
	}
}

@(private = "file")
combine :: proc(s: ^Script, a, b: int) -> bool {
	if s.cells[a].id == 0 || s.cells[b].id == 0 do return false
	key := [2]u16{s.cells[a].id, s.cells[b].id}
	if lig := s.ligatures[key]; lig.id != 0 {
		s.cells[a].id = lig.id
		if !lig.keep do s.cells[b].flags += {.Skip}
		return true
	}
	return false
}

@(private = "file")
visual_letter :: proc(line: ^Script_Line, i: int) -> Letter {
	s := line.s
	id := s.cells[i].id
	if id != 0 {
		g := script_letter(s, id)
		k := line.scale
		g.advance *= line.scale
		if s.display != nil && k >= s.large {
			if image := s.display[s.index[id]-1]; image.w > 0 {
				g.glyph = image
				k /= s.large
			}
		}
		if k != 1 {
			g.w, g.h = math.round(g.w*k), math.round(g.h*k)
			g.off_x *= k
			g.off_y *= k
		}
		return g
	}
	c := s.chars[i]
	if c.props.mirrored && c.level&1 != 0 {
		return letter_of(line.face, bidi.mirror(c.code))
	}
	return letter_of(line.face, c.code)
}

@(private = "file")
position_marks :: proc(line: ^Script_Line) {
	s := line.s
	base, mark, part := -1, -1, 0
	for &cell, i in s.cells {
		if .Skip in cell.flags {
			if base >= 0 && .Ligature in s.cells[base].flags &&
			   .Mark not_in cell.flags {
				part = 1
			}
			continue
		}
		if .Mark not_in cell.flags {
			base, mark, part = i, -1, 0
			continue
		}
		if base < 0 do continue
		target := base
		delta, found := mark_position(
			s, cell.id, s.cells[base].id, part, false,
		)
		if !found && mark >= 0 {
			delta, found = mark_position(
				s, cell.id, s.cells[mark].id, 0, true,
			)
			if found do target = mark
		}
		if found {
			cell.x = s.cells[target].x + delta.x*line.scale
			cell.y = s.cells[target].y + delta.y*line.scale
		}
		if glyph_class(s.classes, cell.id) == 1 {
			base, mark, part = i, -1, 0
		} else {
			mark = i
		}
	}
}

@(private)
shape_line :: proc(
	s: ^Script, font: ^Font, value: string,
	spacing: f32 = 0, dots := false,
	base := bidi.Direction.Auto,
) -> (line: Script_Line) {
	clear(&s.cells)
	clear(&s.chars)
	for c, i in value {
		append(&s.chars, bidi.character(c))
		append(&s.cells, Script_Cell{byte = i32(i)})
	}
	if dots {
		append(&s.chars, bidi.character('…'))
		append(&s.cells, Script_Cell{byte = i32(len(value))})
	}
	resize(&s.order, len(s.cells))
	n, level := bidi.resolve(s.chars[:], s.order[:], base)
	line = {
		s = s, face = font, order = s.order[:n],
		scale = font.script == s ? 1 : font.fallback_scale,
		right = level != 0,
	}
	connect(s)
	prev: rune
	marks := false
	for j in line.order {
		cell := &s.cells[j]
		if .Skip in cell.flags do continue
		c := s.chars[j].code
		g := visual_letter(&line, int(j))
		cell.x = line.width
		if .Mark in cell.flags {
			marks = true
			continue
		}
		k := pair_adjustment(font, prev, c)
		tracking := cell.form&1 == 0 ? spacing : 0
		cell.x += k
		cell.width = k+g.advance+tracking
		line.width += cell.width
		prev = c
	}
	if marks do position_marks(&line)
	return
}

// Elide the logical end of the title, then shape the last
// remaining letter in its new context. The ellipsis belongs
// to the paragraph, even if its last word runs the other way.
@(private)
script_line :: proc(
	ctx: ^Context, s: ^Script, font: ^Font,
	x, y: f32, value: string, color: u32,
	spacing, limit: f32, align: Align, more: bool, leading := false,
) -> (advance: f32, clipped: bool) {
	line := shape_line(s, font, value, spacing)
	if limit > 0 && (more || line.width > limit) {
		clipped = true
		dots := letter_of(font, '…').advance
		if dots > limit do return limit, true
		base := line.right ? bidi.Direction.Right : bidi.Direction.Left
		end := len(value)
		for {
			used: f32
			last := 0
			for item in s.cells {
				if int(item.byte) >= end do break
				if .Skip in item.flags || .Mark in item.flags {
					continue
				}
				last = int(item.byte)
				used += item.width
				if used+dots > limit {
					end = last
					break
				}
			}
			line = shape_line(s, font, value[:end], spacing, true, base)
			if line.width <= limit || end == 0 do break
			if last < end do end = last
		}
	}
	advance = clipped ? limit : line.width
	start := x
	if leading && line.right do start += limit-line.width
	if align == .Right do start -= line.width
	if align == .Center do start -= line.width*0.5
	paint_script(ctx, &line, start, y, color)
	return
}

@(private)
paint_script :: proc(
	ctx: ^Context, line: ^Script_Line, x, y: f32, color: u32,
) {
	clip := headless.current_clip_idx(ctx)
	tint := gpu.pack_hex(color)
	for j in line.order {
		cell := &line.s.cells[j]
		if .Skip in cell.flags do continue
		g := visual_letter(line, int(j))
		if g.w <= 0 do continue
		push_glyph(ctx, g.glyph, x+cell.x, y+cell.y, tint, clip)
	}
}

// Keep byte offsets in logical order. Reorder only the
// glyphs: the SBL Hebrew convention places shin and sin
// dots before vowels. Arabic shadda precedes other vowels.
@(private = "file")
order_marks :: proc(s: ^Script) {
	for &cell, i in s.cells {
		if i == 0 || .Mark not_in cell.flags do continue
		prev := &s.cells[i-1]
		c, p := s.chars[i].code, s.chars[i-1].code
		if c == 0x655 && (p == 0x622 || p == 0x623) {
			// Hamza below precedes a madda or hamza above
			// when the original alef is decomposed.
			prev.id = s.forms[0x625-SCRIPT_START][0]
			cell.id = s.forms[0x653+(p-0x622)-SCRIPT_START][0]
		} else if .Mark in prev.flags &&
		          (c == 0x5C1 || c == 0x5C2 || c == 0x651) {
			for j := i; j > max(i-16, 0) && (.Mark in s.cells[j-1].flags); j -= 1 {
				s.cells[j-1].id, s.cells[j].id = s.cells[j].id, s.cells[j-1].id
			}
		}
	}
}
