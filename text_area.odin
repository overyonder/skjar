package skjar

import "core:slice"
import "core:strconv"
import "core:unicode/utf8"
import "gpu"
import "headless"

// Styled runs use already baked faces. One line, no markup
// parser, shaping pass or temporary string.
Run :: struct {
	text: string,
	ink:  u32,
	font: ^Font,
}

rich_line :: proc(
	ctx: ^Context,
	r: headless.Rect,
	runs: []Run,
) -> (
	width: f32,
	cut: bool,
) {
	clip := headless.current_clip_idx(ctx)
	for run in runs {
		tint := gpu.pack_hex(run.ink)
		prev: rune
		y :=
			r.y +
			r.h / 2 +
			(run.font == nil ? ctx.font.ascent - ctx.font.cell_h / 2 : 5)
		if s := script_of(run.font, run.text); s != nil {
			if width >= r.w do return width, true
			advance, clipped := script_line(ctx, s, run.font, r.x+width, y, run.text, run.ink, 0, r.w-width, .Left, false)
			width += advance
			if clipped do return width, true
			continue
		}
		for ch in run.text {
			g := entry_letter(ctx, run.font, ch, false)
			adjust := pair_adjustment(run.font, prev, ch)
			if width + adjust + g.advance > r.w {
				return width, true
			}
			width += adjust
			prev = ch
			if g.w > 0 do push_glyph(ctx, g.glyph, r.x + width, y, tint, clip)
			width += g.advance
		}
	}
	return
}

// Keep byte offsets for hard line breaks. An idle frame only
// visits visible lines. Call index_text after external edits.
Text_Area :: struct {
	caret:  headless.Caret,
	list:   headless.List,
	starts: [dynamic]int,
	size:   int,
	focus:  bool,
}

index_text :: proc(area: ^Text_Area, s: string) {
	clear(&area.starts)
	append(&area.starts, 0)
	for b, i in transmute([]u8)s do if b == '\n' do append(&area.starts, i + 1)
	area.size = len(s)
	area.caret.view_width = 0
	headless.sync_caret(&area.caret, s)
}

destroy_text_area :: proc(area: ^Text_Area) {
	delete(area.starts)
	area^ = {}
}

@(private)
line_number :: proc(area: ^Text_Area, at: int) -> int {
	i, found := slice.binary_search(area.starts[:], at)
	return found ? i : max(0, i - 1)
}

@(private)
line_end :: proc(area: ^Text_Area, i: int) -> int {
	return(
		i + 1 < len(area.starts) ? area.starts[i + 1] - 1 : area.size \
	)
}

@(private)
vertical_caret :: proc(
	area: ^Text_Area,
	text: string,
	input: ^headless.Input,
	page: int,
) {
	c := &area.caret
	for key in headless.input_keys(input) {
		if key != .Up && key != .Down && key != .Page_Up && key != .Page_Down do continue
		i := line_number(area, c.at)
		target, _ := headless.destination(
			key,
			i,
			len(area.starts),
			page,
		)
		row := clamp(target, 0, len(area.starts) - 1)
		if row == i do continue
		col := utf8.rune_count_in_string(
			text[area.starts[i]:c.at],
		)
		at := area.starts[row]
		end := line_end(area, row)
		for at < end && col > 0 {
			_, n := utf8.decode_rune(text[at:end])
			at += n
			col -= 1
		}
		headless.set_caret(c, at, input.shift_down)
	}
}

// The lexer sees the visible remainder of a line, starting at byte
// offset within the document. Return token length in bytes and colour.
Token :: #type proc(
	rest: string,
	offset: int,
) -> (
	length: int,
	ink: Tag,
)

code_editor :: proc(
	ctx: ^Context,
	r: headless.Rect,
	buf: []u8,
	used: ^int,
	area: ^Text_Area,
	token: Token = nil,
	read_only := false,
) -> headless.Edit {
	return text_area(
		ctx,
		r,
		buf,
		used,
		area,
		numbers = true,
		read_only = read_only,
		token = token,
	)
}

text_area :: proc(
	ctx: ^Context,
	r: headless.Rect,
	buf: []u8,
	used: ^int,
	area: ^Text_Area,
	font: ^Font = nil,
	stride := 21,
	numbers := false,
	read_only := false,
	token: Token = nil,
	title := "Text",
) -> (
	result: headless.Edit,
) {
	assert(stride > 0)
	input := ctx.input
	c := &area.caret
	text := string(buf[:used^])
	if len(area.starts) == 0 || area.size != used^ do index_text(area, text)
	if ctx.reader != nil do headless.describe(ctx, read_only ? .Text : .Field, read_only ? text : title)
	control := headless.pressable(ctx, r.x, r.y, r.w, r.h)
	if ctx.reader != nil && !read_only {
		headless.read_editor(ctx, c, raw_data(buf), .Multiline, len(buf))
	}
	over, hit := control.hovered, control.pressed
	if over || c.dragging do headless.set_cursor(&ctx.frame, .Text)
	if input.mouse_pressed || hit do area.focus = hit
	p := &ctx.theme.palette
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		p[.Field],
		5,
		1,
		focus_border(ctx, r.x, r.y, over, area.focus),
	)
	view := headless.inset(r, 6, 6)
	if area.focus &&
	   (input.key_count > 0 ||
			   input.text_len > 0 ||
			   input.committed || input.replacement != nil) {
		vertical_caret(
			area,
			text,
			input,
			max(1, int(view.h) / stride),
		)
		result = headless.edit_input(
			input,
			buf,
			used,
			c,
			read_only ? .Read_Only : .Multiline,
			&area.starts,
		)
		if result.changed {
			text = string(buf[:used^])
			area.size = used^
		}
		if result.cancelled || result.submitted do area.focus = false
		y := line_number(area, c.at) * stride
		area.list.scroll = clamp(
			area.list.scroll,
			max(0, min(y + stride - int(view.h), y)),
			y,
		)
	}
	if ctx.reader != nil && !read_only do headless.read_edit(ctx, text, c.at, c.mark, area.focus)
	if !read_only do headless.direction_field(ctx, text, c.at, area.focus, hit, .Multiline)
	when ODIN_OS == .Linux {
		if area.focus && !read_only do ctx.text_target = uintptr(c)
	}
	v := rows(ctx, &area.list, view, len(area.starts), stride)
	body := v.area
	headless.push_clip(ctx, body.x, body.y, body.w, body.h)
	defer headless.pop_clip(ctx)
	gutter := numbers ? f32(56) : f32(3)
	body.x += gutter
	body.w -= gutter
	if body.w <= 3 do return
	active := line_number(area, c.at)
	if !area.focus do c.dragging = false
	d := headless.drag(ctx, body, &c.dragging)
	if d.active {
		line := clamp(
			v.first + int(max(0, d.y - v.top) / f32(stride)),
			0,
			len(area.starts) - 1,
		)
		at := area.starts[line]
		if line == active && c.first >= at && c.first <= c.at do at = c.first
		col := entry_hit(
			ctx,
			font,
			text[at:line_end(area, line)],
			clamp(d.x - body.x, 0, body.w),
			width = body.w,
			pan = line == active && c.first == at && c.visual[1] != 0 ? c.pan : -1,
		)
		headless.set_caret(
			c,
			at + col,
			!d.started || input.shift_down,
		)
		active = line
		if c.dragging &&
		   (d.y < body.y || d.y >= body.y + body.h) {
			area.list.scroll = clamp(
				area.list.scroll +
				(d.y < body.y ? -stride : stride),
				0,
				max(0, len(area.starts) * stride - int(body.h)),
			)
			ctx.animating = true
		}
	}
	for i in v.first ..< v.end {
		cell := row_rect(&v, i)
		if numbers {
			number: [24]u8 = ---
			digits := strconv.write_int(
				number[:],
				i64(i + 1),
				10,
			)
			label(
				ctx,
				{cell.x, cell.y, gutter - 12, cell.h},
				digits,
				i == active ? p[.Accent] : p[.Muted],
				font,
				.Right,
			)
		}
		start, end := area.starts[i], line_end(area, i)
		caret := i == active && area.focus && !read_only
		if caret && script_of(font, text[start:end]) == nil {
			if c.view_end != c.at ||
			   c.view_width != body.w ||
			   c.first < start {
				c.first =
					start +
					entry_start(
						ctx,
						font,
						text[start:c.at],
						body.w - 3,
						false,
					)
				c.view_end, c.view_width = c.at, body.w
			}
			start = c.first
		}
		entry_line(
			ctx,
			{body.x, cell.y, body.w, cell.h},
			text[start:end],
			start,
			c,
			font,
			area.focus,
			caret,
			false,
			token,
		)
	}
	return
}
