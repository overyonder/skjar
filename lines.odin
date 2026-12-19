package skjar

import "core:math"
import "core:unicode/utf8"
import "gpu"
import "headless"

// A proportional face at one size. Several fonts can share
// an atlas. The fallback font borrows the same texture.
Font :: struct {
	latin:          [256]Letter,
	extended:       map[rune]Letter,
	fallback:       ^Font,
	fallback_scale: f32,
}

// Select extended characters by Unicode code point. A nil
// selection includes the whole face. Keep any fallback alive
// until the last line has been drawn.
bake_font :: proc(
	font: ^Font,
	atlas: ^Atlas,
	bytes: []u8,
	height, scale: f32,
	used: []bool = nil,
	fallback: ^Font = nil,
	fallback_scale: f32 = 1,
) {
	face := open_typeface(bytes, height)
	defer close_typeface(&face)
	clear(&font.extended)
	font.latin = {}
	font.fallback = fallback
	font.fallback_scale = fallback_scale
	for id, code in face.index {
		if code < 32 || id == 0 do continue
		if code >= 256 &&
		   used != nil &&
		   code != '…' &&
		   (code >= len(used) || !used[code]) {
			continue
		}
		letter := bake_letter(atlas, &face, id, scale)
		if code < 256 {
			font.latin[code] = letter
		} else {
			font.extended[rune(code)] = letter
		}
	}
}

destroy_font :: proc(font: ^Font) {
	delete(font.extended)
	font^ = {}
}

letter_of :: proc(font: ^Font, ch: rune) -> Letter {
	if ch < 32 do return font.latin[' ']
	fallback := font.fallback
	if ch < 256 && (ch < 127 || ch >= 160) {
		letter := font.latin[ch]
		if letter.advance != 0 do return letter
		if fallback != nil do return fallback.latin[ch]
	}
	if g, found := font.extended[ch]; found do return g
	if fallback != nil {
		if g, found := fallback.extended[ch]; found {
			k := font.fallback_scale
			if k != 1 {
				g.w = math.round(g.w * k)
				g.h = math.round(g.h * k)
				g.off_x *= k
				g.off_y *= k
				g.advance *= k
			}
			return g
		}
	}
	return font.latin['?']
}

measure_line :: proc(
	font: ^Font,
	value: string,
	spacing: f32 = 0,
) -> (
	width: f32,
) {
	for ch in value do width += letter_of(font, ch).advance + spacing
	return
}

// Draw at the baseline, leaving room for an ellipsis when
// the line exceeds max_w. A zero width leaves it unclipped.
Align :: enum {
	Left,
	Center,
	Right,
}

push_line :: proc(
	ctx: ^Context,
	font: ^Font,
	x, y: f32,
	value: string,
	color: u32,
	spacing: f32 = 0,
	max_w: f32 = 0,
	align: Align = .Left,
	more := false,
) {
	pen := x
	if align != .Left {
		width := measure_line(font, value, spacing)
		if max_w > 0 do width = min(width, max_w)
		pen -= align == .Center ? width * 0.5 : width
	}
	clip := headless.current_clip_idx(&ctx.frame)
	tint := gpu.pack_hex(color)
	bound := pen + max_w
	suffix: Letter
	if max_w > 0 do suffix = letter_of(font, '…')
	cut, at := -1, pen
	for ch in value {
		g := letter_of(font, ch)
		if max_w > 0 {
			if cut < 0 &&
			   pen + g.advance + suffix.advance > bound {
				cut, at = len(ctx.quads), pen
			}
			if pen + g.advance > bound {
				resize(&ctx.quads, cut)
				if at + suffix.advance <= bound do push_glyph(ctx, suffix.glyph, at, y, tint, clip)
				return
			}
		}
		if g.w > 0 do push_glyph(ctx, g.glyph, pen, y, tint, clip)
		pen += g.advance + spacing
	}
	if more && max_w > 0 {
		if cut >= 0 {
			resize(&ctx.quads, cut)
			pen = at
		}
		if pen + suffix.advance <= bound do push_glyph(ctx, suffix.glyph, pen, y, tint, clip)
	}
}

// Fit a suffix in one backward walk. A nil face uses the fixed cell.
tail :: proc(
	ctx: ^Context,
	value: string,
	width: f32,
	font: ^Font = nil,
) -> (
	part: string,
	used: f32,
) {
	end := len(value)
	for end > 0 {
		ch, n := utf8.decode_last_rune(value[:end])
		advance :=
			font == nil ? ctx.font.cell_w : letter_of(font, ch).advance
		if used + advance > width do break
		used += advance
		end -= n
	}
	return value[end:], used
}

// Break at the last space that fit. Even a box narrower than its
// first glyph consumes that glyph. Preserve explicit line breaks.
@(private = "file")
wrap_line :: proc(
	font: ^Font,
	cell: f32,
	value: string,
	width: f32,
	words := true,
) -> (
	line, rest: string,
) {
	last := 0
	room := width
	for ch, i in value {
		if ch == '\n' do return value[:i], value[i + 1:]
		room -= font == nil ? cell : letter_of(font, ch).advance
		if room < 0 && i > 0 {
			stop := last > 0 ? last : i
			forward := stop
			for forward < len(value) && value[forward] == ' ' do forward += 1
			return value[:stop], value[forward:]
		}
		if words && ch == ' ' do last = i
	}
	return value, ""
}

// A frame-local range, valid even if subsequent paragraphs grow
// the backing array. The caller keeps the text alive through paint.
Paragraph :: struct {
	font:         ^Font,
	width:        f32,
	first, count: int,
}

// A nil font uses the window's built-in monospace face.
wrap :: proc(
	ctx: ^Context,
	value: string,
	width: f32,
	font: ^Font = nil,
	words := true,
) -> Paragraph {
	first := len(ctx.lines)
	cell := font == nil ? ctx.font.cell_w : f32(0)
	rest := value
	for rest != "" {
		line: string
		line, rest = wrap_line(font, cell, rest, width, words)
		append(&ctx.lines, line)
	}
	return {font, width, first, len(ctx.lines) - first}
}

// Borrow only until the next call to wrap.
line_range :: proc(
	ctx: ^Context,
	block: Paragraph,
) -> []string {
	return ctx.lines[block.first:][:block.count]
}

// The same breaks give the scroll extent and the painted lines.
// A line limit adds an ellipsis to the last visible line.
paragraph :: proc(
	ctx: ^Context,
	x: f32,
	y: ^f32,
	block: Paragraph,
	color: u32,
	leading: f32 = 22,
	limit: int = max(int),
) {
	count := clamp(limit, 0, block.count)
	for line, i in line_range(ctx, block)[:count] {
		more := i + 1 == count && count < block.count
		if block.width > 0 {
			if block.font == nil {
				push_text(
					ctx,
					x,
					y^ - ctx.font.ascent,
					line,
					color,
					block.width,
					more,
				)
			} else {
				push_line(
					ctx,
					block.font,
					x,
					y^,
					line,
					color,
					max_w = block.width,
					more = more,
				)
			}
		}
		y^ += leading
	}
}

// Keep the last characters of a path visible, with room for a caret.
// Return whether the caller should offer the complete text on hover.
field_text :: proc(
	ctx: ^Context,
	font: ^Font,
	x, y, width: f32,
	value: string,
	focus: bool,
	color := u32(0),
) -> bool {
	p := &ctx.theme.palette
	ink := color == 0 ? p[.Text] : color
	part, used := tail(ctx, value, width, font)
	truncated := len(part) != len(value)
	left := x
	if truncated {
		dots := letter_of(font, '…').advance
		if dots > width do return true
		for used + dots > width && part != "" {
			ch, n := utf8.decode_rune(part)
			used -= letter_of(font, ch).advance
			part = part[n:]
		}
		push_line(ctx, font, x, y, "…", ink)
		left += dots
	}
	push_line(ctx, font, left, y, part, ink)
	if focus do push_rect(ctx, left + used + 2, y - 13, 1, 17, p[.Accent])
	return truncated
}
