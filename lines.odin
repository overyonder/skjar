package skjar

import "base:runtime"
import "core:math"
import "core:simd"
import "core:unicode/utf8"
import "gpu"
import "headless"

// Pairs with the same adjustment share one bit in each
// alphabet. The last slot can hold a typographic mark.
Pair_Kerning :: struct {
	left, right: [128]u16,
	extra:       rune,
}

// A proportional face at one size. Several fonts can share
// an atlas. The fallback font borrows the same texture.
Font :: struct {
	latin:           [256]Letter,
	ascent, descent: f32,
	extended:        map[rune]Letter,
	fallback:        ^Font,
	fallback_scale:  f32,
	pairs:           ^Pair_Kerning,
	adjustment:      f32, // Added between two matching letters
	script:          ^Script,
}

// The same pair moves the pen in measurement and drawing.
pair_adjustment :: #force_inline proc(
	font: ^Font,
	left, right: rune,
) -> f32 {
	if font == nil || font.pairs == nil do return 0
	pairs := font.pairs
	a, b := u32(left), u32(right)
	if a >= 127 {
		if left != pairs.extra do return 0
		a = 127
	}
	if b >= 127 {
		if right != pairs.extra do return 0
		b = 127
	}
	kern := pairs.left[a] & pairs.right[b] != 0
	return kern ? font.adjustment : 0
}

// Bit zero of the first word is U+0000.
uses_character :: #force_inline proc(used: []u64, code: int) -> bool {
	word := uint(code) >> 6
	return word < uint(len(used)) &&
	       used[word] >> (uint(code)&63) & 1 != 0
}

// Select extended characters with one bit per code point.
// A nil slice includes the whole face. Keep any fallback alive
// until the last line has been drawn. Pass a long-lived
// script allocator to bake Arabic joins and Hebrew marks.
// Keep the trusted face bytes alive through destroy_font.
bake_font :: proc(
	font: ^Font,
	atlas: ^Atlas,
	bytes: []u8,
	height, scale: f32,
	used: []u64 = nil,
	fallback: ^Font = nil,
	fallback_scale: f32 = 1,
	script_allocator: runtime.Allocator = {},
	script_display_scale: f32 = 1,
) {
	face := open_typeface(bytes, height)
	defer close_typeface(&face)
	clear(&font.extended)
	font.latin = {}
	font.pairs, font.adjustment = nil, 0
	font.ascent, font.descent = face.ascent, face.descent
	font.fallback = fallback
	font.fallback_scale = fallback_scale
	destroy_script(font.script)
	font.script = nil
	if script_allocator.procedure != nil {
		font.script = bake_script(
			atlas, &face, bytes, scale, script_allocator, used, script_display_scale,
		)
	}
	// Growing a map copies it, and the face says how many there are.
	extended := 0
	for id, code in face.index {
		if id != 0 && code >= 256 &&
		   (used == nil || uses_character(used, code)) {
			extended += 1
		}
	}
	reserve(&font.extended, extended+1)
	for id, code in face.index {
		if code < 32 || id == 0 do continue
		if code >= 256 &&
		   used != nil &&
		   code != '…' &&
		   !uses_character(used, code) {
			continue
		}
		letter: Letter
		if font.script != nil && font.script.index[id] != 0 {
			letter = script_letter(font.script, id)
		} else {
			letter = bake_letter(atlas, &face, id, scale)
		}
		if code < 256 {
			font.latin[code] = letter
		} else {
			font.extended[rune(code)] = letter
		}
	}
}

destroy_font :: proc(font: ^Font) {
	destroy_script(font.script)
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
	bytes := transmute([]u8)value
	latin := &font.latin
	prev: rune
	for i := 0; i < len(bytes); {
		b := bytes[i]
		if b >= 32 && b < 127 {
			l := latin[b]
			if l.advance != 0 {
				width += pair_adjustment(font, prev, rune(b))
				width += l.advance + spacing
				prev = rune(b)
				i += 1
				continue
			}
		}
		ch, n := utf8.decode_rune_in_string(value[i:])
		if uses_script(ch) {
			if s := script_face(font); s != nil {
				return shape_line(s, font, value, spacing).width
			}
		}
		width += pair_adjustment(font, prev, ch)
		width += letter_of(font, ch).advance + spacing
		prev = ch
		i += n
	}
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
	if ctx.reader != nil {
		width := measure_line(font, value, spacing)
		if max_w > 0 do width = min(width, max_w)
		left := x
		if align == .Right do left -= width
		if align == .Center do left -= width/2
		headless.read_line(ctx, {left, y-font.ascent, width, font.ascent-font.descent}, value)
	}
	if s := script_of(font, value); s != nil {
		return script_line(ctx, s, font, x, y, value, color, spacing, max_w, align, more)
	}
	pen := x
	if align != .Left {
		width := measure_line(font, value, spacing)
		if max_w > 0 do width = min(width, max_w)
		pen -= align == .Center ? width * 0.5 : width
	}
	clip := headless.current_clip_idx(&ctx.frame)
	tint := gpu.pack_hex(color)
	start := pen
	prev: rune
	if max_w <= 0 {
		// Fast path for unclipped labels: hoist invariants and write directly
		// into reserved quad slots so ASCII runs avoid per-glyph bounds checks.
		bytes := transmute([]u8)value
		n := len(bytes)
		if n == 0 do return 0, false
		count := len(ctx.quads)
		if count + n > cap(ctx.quads) && !ctx.mapped {
			reserve(&ctx.quads, max(count + n, 2 * cap(ctx.quads)))
		}
		if count + n <= cap(ctx.quads) {
			latin := &font.latin
			dst := raw_data(ctx.quads)
			k := ctx.glyph_scale
			dx, dy := ctx.density.x, ctx.density.y
			px, py := ctx.pixel.x, ctx.pixel.y
			base_py := (y + ctx.origin.y) * dy
			left := ctx.origin.x
			V :: #simd[2]f32
			wr := count
			for i := 0; i < n; {
				b := bytes[i]
				ch := rune(b)
				g: Letter
				if b >= 32 && b < 127 {
					g = latin[b]
					if g.advance != 0 {
						i += 1
					} else {
						step: int
						ch, step = utf8.decode_rune_in_string(value[i:])
						g = letter_of(font, ch)
						i += step
					}
				} else {
					step: int
					ch, step = utf8.decode_rune_in_string(value[i:])
					g = letter_of(font, ch)
					i += step
				}
				pen += pair_adjustment(font, prev, ch)
				prev = ch
				if g.w > 0 && g.h > 0 {
					p := V{(pen+left)*dx, base_py} +
					     V{g.off_x, g.off_y} * k
					bias := simd.copysign(V(0.49999997), p)
					origin := transmute([2]f32)simd.trunc(p + bias)
					dst[wr] = gpu.UI_Quad {
						rect = {
							origin.x * px,
							origin.y * py,
							g.w * k * px,
							g.h * k * py,
						},
						uv = {g.u0, g.v0, g.u1, g.v1},
						color = tint,
						clip_index = clip,
						flags = gpu.QUAD_FLAG_GLYPH,
					}
					wr += 1
				}
				pen += g.advance + spacing
			}
			(^runtime.Raw_Dynamic_Array)(&ctx.quads).len = wr
			return pen - start, false
		}
		for ch in value {
			g := letter_of(font, ch)
			pen += pair_adjustment(font, prev, ch)
			prev = ch
			if g.w > 0 do push_glyph(ctx, g.glyph, pen, y, tint, clip)
			pen += g.advance + spacing
		}
		return pen - start, false
	}
	// Accumulate from zero, just as measure_line does. Adding
	// a large screen origin to each advance can clip a line
	// that fits exactly at the left edge of the window.
	pen = 0
	suffix := letter_of(font, '…')
	cut, at := -1, pen
	for ch in value {
		g := letter_of(font, ch)
		before := pen
		pen += pair_adjustment(font, prev, ch)
		prev = ch
		if cut < 0 &&
		   pen + g.advance + suffix.advance > max_w {
			cut, at = len(ctx.quads), before
		}
		if pen + g.advance > max_w {
			resize(&ctx.quads, cut)
			if at + suffix.advance <= max_w do push_glyph(ctx, suffix.glyph, start+at, y, tint, clip)
			return max_w, true
		}
		if g.w > 0 do push_glyph(ctx, g.glyph, start+pen, y, tint, clip)
		pen += g.advance + spacing
	}
	if more && max_w > 0 {
		if cut >= 0 {
			resize(&ctx.quads, cut)
			pen = at
		}
		if pen + suffix.advance <= max_w do push_glyph(ctx, suffix.glyph, start+pen, y, tint, clip)
		return max_w, true
	}
	return pen, false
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
	if s := script_of(font, value); s != nil {
		return script_suffix(s, font, value, width)
	}
	end := len(value)
	next: rune
	for end > 0 {
		ch, n := utf8.decode_last_rune(value[:end])
		advance :=
			font == nil ? ctx.font.cell_w : letter_of(font, ch).advance
		advance += pair_adjustment(font, ch, next)
		next = ch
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
	if s := script_of(font, value); s != nil {
		wrap_script(ctx, s, font, value, width, words)
		return {font, width, first, len(ctx.lines) - first}
	}
	cell := font == nil ? ctx.font.cell_w : f32(0)
	// Carry the width since the last space. A wrapped word never
	// needs to be decoded again to decide its next line break.
	start, space := 0, -1
	used, word := f32(0), f32(0)
	bytes := transmute([]u8)value
	prev: rune
	for i := 0; i < len(bytes); {
		b := bytes[i]
		if b == '\n' {
			append(&ctx.lines, value[start:i])
			start, space, used = i + 1, -1, 0
			prev = 0
			i += 1
			continue
		}
		advance: f32
		step := 1
		ch := rune(b)
		if font == nil {
			if b >= 128 {
				_, step = utf8.decode_rune_in_string(value[i:])
			}
			advance = cell
		} else if b >= 32 && b < 127 && font.latin[b].advance != 0 {
			advance = font.latin[b].advance
		} else {
			ch, step = utf8.decode_rune_in_string(value[i:])
			advance = letter_of(font, ch).advance
		}
		kern := pair_adjustment(font, prev, ch)
		if words && b == ' ' && i > start {
			space, word = i, 0
		} else if space >= 0 {
			// Keep the exact width from the word's own origin.
			if i > space+1 do word += kern
			word += advance
		}
		used += kern
		used += advance
		if used > width && i > start {
			if space > start {
				append(&ctx.lines, value[start:space])
				start, used = space + 1, word
			} else {
				append(&ctx.lines, value[start:i])
				start, used = i, advance
			}
			space = -1
		}
		prev = start > i ? 0 : ch
		i += step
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
		if used + dots > width {
			part, used = tail(ctx, value[:end], width-dots, font)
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
