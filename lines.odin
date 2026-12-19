package skjar

import "core:math"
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
push_line :: proc(
	ctx: ^Context,
	font: ^Font,
	x, y: f32,
	value: string,
	color: u32,
	spacing: f32 = 0,
	max_w: f32 = 0,
) {
	pen := x
	clip := headless.current_clip_idx(&ctx.frame)
	tint := gpu.pack_hex(color)
	limit := max_w > 0
	ellipsis: Letter
	if limit do ellipsis = letter_of(font, '…')
	for ch, i in value {
		g := letter_of(font, ch)
		if limit &&
		   pen + g.advance + ellipsis.advance > x + max_w {
			if pen + measure_line(font, value[i:], spacing) >
			   x + max_w {
				if pen + ellipsis.advance <= x + max_w {
					push_glyph(
						ctx,
						ellipsis.glyph,
						pen,
						y,
						tint,
						clip,
					)
				}
				return
			}
			limit = false
		}
		if g.w > 0 do push_glyph(ctx, g.glyph, pen, y, tint, clip)
		pen += g.advance + spacing
	}
}
