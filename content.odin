package skjar

import "gpu"
import "headless"

Text_Style :: enum {
	Body,
	Heading,
	Muted,
}

@(private)
text_ink :: #force_inline proc(
	f: ^Frame,
	style: Text_Style,
) -> u32 {
	switch style {
	case .Body:
		return f.theme.palette[.Text]
	case .Muted:
		return f.theme.palette[.Muted]
	case .Heading:
		return f.theme.palette[.Accent]
	}
	unreachable()
}

text :: proc {
	text_at,
	text_cell,
	text_parts,
}

@(private)
text_at :: #force_inline proc(
	f: ^Frame,
	at: [2]f32,
	part: string,
	style: Text_Style = .Body,
) -> bool {
	return push_text(f, at.x, at.y, part, text_ink(f, style))
}

// A horizontal line consumes only the space actually written. No
// measurement pass precedes drawing, even for non-ASCII fragments.
@(private)
parts :: proc(
	c: ^Layout,
	a, b: string,
	tail: []string,
	style: Text_Style,
	height: f32,
) -> bool {
	f := c.f
	font := f.font
	r := c.area
	if c.axis == .Vertical do r = cell(c, 0, height)
	if font == nil || r.w <= 0 || r.h <= 0 do return true
	clip := headless.current_clip_idx(f)
	col := gpu.pack_hex(text_ink(f, style))
	x := r.x
	y := r.y + (r.h - font.cell_h) / 2 + font.ascent
	truncated := false
	outer: for i in 0 ..< 2 + len(tail) {
		s := i == 0 ? a : i == 1 ? b : tail[i - 2]
		for ch in s {
			if x + font.cell_w > r.x + r.w {
				truncated = true
				break outer
			}
			emit_glyph(f, font, ch, x, y, col, clip)
			x += font.cell_w
		}
	}
	if c.axis == .Horizontal do headless.take(&c.strip, 0, x - r.x)
	return truncated
}

@(private)
text_cell :: #force_inline proc(
	c: ^Layout,
	part: string,
	style: Text_Style = .Body,
	width: f32 = 0,
	height: f32 = 24,
) -> bool {
	if c.axis == .Horizontal && width == 0 do return parts(c, part, "", nil, style, height)
	r := cell(c, width, height)
	return label(c.f, r, part, text_ink(c.f, style))
}

@(private)
text_parts :: #force_inline proc(
	c: ^Layout,
	first, second: string,
	tail: ..string,
) -> bool {
	return parts(c, first, second, tail, .Body, 24)
}

heading :: proc {
	heading_at,
	heading_cell,
}

@(private)
heading_cell :: #force_inline proc(
	c: ^Layout,
	title: string,
) -> bool {
	return text_cell(c, title, .Heading, height = 32)
}

theme :: #force_inline proc(f: ^Frame, mode: Mode) {
	if f.theme.preferences.mode == mode do return
	f.theme.preferences.mode = mode
	f.theme.dirty = true
}

rect :: #force_inline proc(
	f: ^Frame,
	r: Rect,
	ink: Tag,
	radius: f32 = 0,
) {
	push_rect(
		f,
		r.x,
		r.y,
		r.w,
		r.h,
		f.theme.palette[ink],
		radius,
	)
}

line :: #force_inline proc(
	f: ^Frame,
	a, b: [2]f32,
	ink: Tag,
	width: f32 = 1,
) {
	stroke(f, a.x, a.y, b.x, b.y, f.theme.palette[ink], width)
}

Fit   :: enum {
	Contain,
	Cover,
	Stretch,
}
image :: proc {
	image_at,
	image_cell,
}

@(private)
image_at :: #force_inline proc(
	f: ^Frame,
	r: Rect,
	tile: Glyph,
	fit: Fit = .Contain,
) {
	if fit == .Stretch {
		push_image(f, tile, r.x, r.y, r.w, r.h)
	} else {
		fit_image(
			f,
			tile,
			r.x,
			r.y,
			r.w,
			r.h,
			fill = fit == .Cover,
		)
	}
}

@(private)
image_cell :: #force_inline proc(
	c: ^Layout,
	tile: Glyph,
	fit: Fit = .Contain,
	size: f32 = 0,
) {
	side :=
		size > 0 ? size : c.axis == .Horizontal ? c.area.h : tile.h
	image_at(c.f, cell(c, side, side), tile, fit)
}
