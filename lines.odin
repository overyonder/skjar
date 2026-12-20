package skjar

import "core:math"
import "core:unicode/utf8"
import "gpu"
import "headless"

// A proportional face at one size. Several fonts can share
// an atlas. The fallback font borrows the same texture.
Font :: struct {
	latin:           [256]Letter,
	ascent, descent: f32,
	extended:        map[rune]Letter,
	fallback:        ^Font,
	fallback_scale:  f32,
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
	font.ascent, font.descent = face.ascent, face.descent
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

letter_of :: #force_inline proc(
	font: ^Font,
	ch: rune,
) -> Letter {
	if ch < 32 do return font.latin[' ']
	fallback := font.fallback
	if ch < 256 && (ch < 127 || ch >= 160) {
		letter := font.latin[ch]
		if letter.advance != 0 do return letter
		if fallback != nil do return fallback.latin[ch]
	}
	return extended_letter(font, ch)
}

@(private = "file")
extended_letter :: proc(font: ^Font, ch: rune) -> Letter {
	fallback := font.fallback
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
) -> (
	advance: f32,
	clipped: bool,
) {
	pen := x
	if align != .Left {
		width := measure_line(font, value, spacing)
		if max_w > 0 do width = min(width, max_w)
		pen -= align == .Center ? width * 0.5 : width
	}
	clip := headless.current_clip_idx(&ctx.frame)
	tint := gpu.pack_hex(color)
	start := pen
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
				return max_w, true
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
		return max_w, true
	}
	return pen - start, false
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
	// Carry the width since the last space. A wrapped word never
	// needs to be decoded again to decide its next line break.
	start, space := 0, -1
	used, before := f32(0), f32(0)
	for ch, i in value {
		if ch == '\n' {
			append(&ctx.lines, value[start:i])
			start, space, used = i + 1, -1, 0
			continue
		}
		advance :=
			font == nil ? cell : letter_of(font, ch).advance
		if words && ch == ' ' && i > start do space, before = i, used + advance
		if used + advance > width && i > start {
			if space > start {
				append(&ctx.lines, value[start:space])
				start, used = space + 1, used - before
			} else {
				append(&ctx.lines, value[start:i])
				start, used = i, 0
			}
			space = -1
		}
		used += advance
	}
	if start < len(value) do append(&ctx.lines, value[start:])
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
	cursor := -1,
	hint := "",
) -> bool {
	if width <= 0 do return value != ""
	p := &ctx.theme.palette
	ink := color == 0 ? p[.Text] : color
	end := cursor < 0 ? len(value) : cursor
	part, used := tail(ctx, value[:end], width, font)
	clipped := len(part) < end
	left := x
	if clipped && cursor < 0 && font != nil {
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
	visible := value[end - len(part):]
	if value == "" do visible, ink = hint, p[.Muted]
	if font == nil {
		push_text(
			ctx,
			x,
			y - ctx.font.ascent,
			visible,
			ink,
			width,
		)
	} else {
		push_line(
			ctx,
			font,
			left,
			y,
			visible,
			ink,
			max_w = max(1, width - (left - x)),
		)
	}
	if focus do push_rect(ctx, left + used + 2, y - 13, 1, 17, p[.Accent])
	return clipped
}

// Prefer a display face for a short heading. The prepared paragraph
// supplies both the scroll extent and the fallback for long titles.
heading_at :: proc(
	ctx: ^Context,
	x, y: f32,
	block: Paragraph,
	display: ^Font,
	ink: u32,
	spacing: f32 = 0,
	two_lines := true,
	leading: f32 = 24,
	raise: f32 = 4,
) -> f32 {
	if block.count == 0 || block.width <= 0 do return y
	if block.count == 1 {
		title := line_range(ctx, block)[0]
		first := len(ctx.quads)
		_, clipped := push_line(
			ctx,
			display,
			x,
			y,
			title,
			ink,
			spacing,
			block.width,
		)
		if !clipped do return y
		resize(&ctx.quads, first)
	}
	two := block.count > 1 && two_lines
	base := two ? y - raise : y
	paragraph(ctx, x, &base, block, ink, leading, two ? 2 : 1)
	return two ? y + leading - raise : y
}
