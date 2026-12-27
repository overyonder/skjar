package skjar

import "core:unicode/utf8"
import "gpu"
import "headless"

@(private)
entry_letter :: #force_inline proc(
	ctx: ^Context,
	font: ^Font,
	ch: rune,
	mask: bool,
) -> Letter {
	code := mask ? rune('*') : ch
	if font != nil do return letter_of(font, code)
	mono := ctx.font
	if code == '\t' do return {advance = 4 * mono.cell_w}
	id: u16
	if int(code) < len(mono.index) do id = mono.index[code]
	return {
		code <= ' ' ? Glyph{} : mono.glyphs[id],
		mono.cell_w,
	}
}

// Walk no farther than the visible prefix on a hit. A masked
// field never sends the original characters to the atlas.
@(private)
entry_hit :: proc(
	ctx: ^Context,
	font: ^Font,
	text: string,
	dx: f32,
	mask := false,
	width := f32(0),
	pan := f32(-1),
) -> int {
	if !mask {
		if s := script_of(font, text); s != nil {
			line := shape_line(s, font, text)
			return nearest_stop(stops(&line, len(text)), dx-script_origin(&line, width, pan))
		}
	}
	x: f32
	prev: rune
	for ch, i in text {
		if !mask do x += pair_adjustment(font, prev, ch)
		prev = ch
		w := entry_letter(ctx, font, ch, mask).advance
		if dx < x + w / 2 do return i
		x += w
	}
	return len(text)
}

@(private)
entry_start :: proc(
	ctx: ^Context,
	font: ^Font,
	s: string,
	width: f32,
	mask: bool,
) -> int {
	at := len(s)
	left := width
	next: rune
	for at > 0 {
		ch, n := utf8.decode_last_rune(s[:at])
		if !mask do left -= pair_adjustment(font, ch, next)
		next = ch
		left -= entry_letter(ctx, font, ch, mask).advance
		if left < 0 do break
		at -= n
	}
	return at
}

// Stream an editable line. Reserve the highlight before the
// glyphs and complete its width while placing them.
@(private)
entry_line :: proc(
	ctx: ^Context,
	r: headless.Rect,
	text: string,
	offset: int,
	c: ^headless.Caret,
	font: ^Font,
	active, caret, mask: bool,
	token: Token = nil,
) -> (
	clipped: bool,
) {
	if r.w <= 0 do return text != ""
	if !mask {
		if s := script_of(font, text); s != nil {
			return script_entry(ctx, s, font, text, r, c, offset, active, caret, false)
		}
	}
	if caret do c.visual, c.rtl = {}, false
	p := &ctx.theme.palette
	x := r.x
	y :=
		r.y +
		r.h / 2 +
		(font == nil ? ctx.font.ascent - ctx.font.cell_h * 0.5 : 5)
	a, b := headless.selection(c)
	highlight := -1
	start := r.x
	cursor := f32(-1)
	clip := headless.current_clip_idx(ctx)
	col := gpu.pack_hex(p[.Text])
	end := offset + len(text)
	next := 0
	prev: rune
	for ch, i in text {
		index := offset + i
		if !mask do x += pair_adjustment(font, prev, ch)
		prev = ch
		if caret && index == c.at do cursor = x
		g := entry_letter(ctx, font, ch, mask)
		if x + g.advance > r.x + r.w {
			clipped = true
			break
		}
		if token != nil && i >= next {
			n, tag := token(text[i:], index)
			col = gpu.pack_hex(p[tag])
			next = i + max(1, n)
		}
		if active && index >= a && index < b && highlight < 0 {
			start, highlight = x, len(ctx.quads)
			push_rect(ctx, x, y - 14, 1, 19, p[.Selection])
		}
		if highlight >= 0 && index == b {
			ctx.quads[highlight].rect.z = x - start
			highlight = -1
		}
		if g.w > 0 do push_glyph(ctx, g.glyph, x, y, col, clip)
		x += g.advance
	}
	if highlight >= 0 do ctx.quads[highlight].rect.z = x - start
	if caret && c.at == end && !clipped do cursor = x
	if cursor >= 0 do push_rect(ctx, cursor + 1, y - 13, 1, 17, p[.Accent])
	return
}

// Use this when an application dispatches keys before drawing,
// for example a table filter or a path with a browse accessory.
// To accept native value edits, identify the same writable
// buffer and byte limit passed to edit_input.
entry :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: string,
	focus: bool,
	c: ^headless.Caret,
	hint: string = "",
	font: ^Font = nil,
	kind: headless.Entry = .Text,
	reserve: f32 = 0,
	enabled := true,
	id: u64 = 0,
	limit := 0,
	buffer: rawptr = nil,
) -> (
	state: headless.Interaction,
	clipped: bool,
) {
	a := r
	a.w -= reserve
	if ctx.reader != nil {
		role := kind == .Password ? headless.Role.Password : headless.Role.Field
		title := hint != "" ? hint : kind == .Password ? "Password" : "Text"
		headless.describe(ctx, role, title, value = value, caret = c.at, mark = c.mark, focused = focus && enabled)
	}
	state = headless.pressable(
		ctx,
		a.x,
		a.y,
		a.w,
		a.h,
		id,
		enabled = enabled,
	)
	if ctx.reader != nil {
		headless.read_editor(ctx, c, buffer, kind, limit)
	}
	state.focused = (focus || state.pressed) && enabled
	if enabled && (state.hovered || c.dragging) do headless.set_cursor(&ctx.frame, .Text)
	headless.direction_field(
		ctx,
		value,
		c.at,
		state.focused,
		state.pressed,
		kind,
	)
	p := &ctx.theme.palette
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		p[.Chip],
		6,
		1,
		focus_border(
			ctx,
			r.x,
			r.y,
			state.hovered && enabled,
			state.focused,
		),
	)
	a = headless.inset(a, 12, 0)
	clipped = entry_content(
		ctx,
		a,
		value,
		state.focused,
		c,
		hint,
		font,
		kind,
	)
	return
}

@(private)
entry_content :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: string,
	focus: bool,
	c: ^headless.Caret,
	hint: string,
	font: ^Font,
	kind: headless.Entry,
) -> bool {
	if r.w <= 0 do return value != ""
	mask := kind == .Password
	headless.sync_caret(c, value)
	if !focus && !mask && value != "" {
		c.first, c.view_width, c.view_end = 0, 0, -1
		c.dragging, c.visual, c.rtl = false, {}, false
		ink := ctx.theme.palette[.Text]
		if font == nil do return label(ctx, r, value, ink)
		y := r.y + r.h/2 + 5
		if s := script_of(font, value); s != nil {
			_, clipped := script_line(ctx, s, font, r.x, y, value, ink, 0, r.w, .Left, false, leading = true)
			return clipped
		}
		_, clipped := push_line(ctx, font, r.x, y, value, ink, max_w = r.w)
		return clipped
	}
	if !mask {
		if s := script_of(font, value); s != nil {
			when ODIN_OS == .Linux {
				if focus && kind != .Read_Only do ctx.text_target, ctx.text_password = uintptr(c), false
			}
			return script_entry(
				ctx, s, font, value, r, c, 0, focus, focus && kind != .Read_Only, true,
			)
		}
	}
	c.visual, c.rtl = {}, false
	end := focus ? c.at : len(value)
	first := c.first
	if c.view_end == -1 && ctx.input.mouse_pressed {
		first = 0
	} else if c.view_width != r.w || c.view_end != end {
		first = entry_start(
			ctx,
			font,
			value[:end],
			r.w - 3,
			mask,
		)
	}
	if focus {
		when ODIN_OS == .Linux {
			if kind != .Read_Only do ctx.text_target, ctx.text_password = uintptr(c), mask
		}
		d := headless.drag(ctx, r, &c.dragging)
		if d.active {
			if !d.started && d.x < r.x && first > 0 {
				_, n := utf8.decode_last_rune(value[:first])
				first -= n
				ctx.animating = true
			}
			at :=
				first +
				entry_hit(
					ctx,
					font,
					value[first:],
					clamp(d.x - r.x, 0, max(0, r.w - 2)),
					mask,
				)
			if !d.started &&
			   d.x >= r.x + r.w &&
			   at < len(value) {
				_, n := utf8.decode_rune(value[at:])
				at += n
				first = entry_start(
					ctx,
					font,
					value[:at],
					r.w - 3,
					mask,
				)
				ctx.animating = true
			}
			headless.set_caret(
				c,
				at,
				!d.started || ctx.input.shift_down,
			)
			end = at
		}
	} else {
		c.dragging = false
	}
	c.first, c.view_width, c.view_end = first, r.w, end
	if value == "" && hint != "" do label(ctx, r, hint, ctx.theme.palette[.Muted], font)
	cut := entry_line(
		ctx,
		r,
		value[first:],
		first,
		c,
		font,
		focus,
		focus && kind != .Read_Only,
		mask,
	)
	return cut || first > 0
}

field_buffer :: proc(
	ctx: ^Context,
	r: headless.Rect,
	buf: []u8,
	used: ^int,
	focused: ^bool,
	c: ^headless.Caret,
	hint: string,
	font: ^Font = nil,
	kind: headless.Entry = .Text,
	id: u64 = 0,
) -> (
	result: headless.Edit,
) {
	if id != 0 && !ctx.input.mouse_pressed {
		if ctx.focus == id || ctx.tab_count > 0 do result = headless.edit_field(ctx, id, buf, used, c, kind)
		focused^ = ctx.focus == id
	} else {
		if ctx.input.mouse_pressed {
			_, hit := headless.hit_rect(ctx, r.x, r.y, r.w, r.h)
			focused^ = hit
		}
		if focused^ {
			result = headless.edit_input(
				ctx.input,
				buf,
				used,
				c,
				kind,
			)
			if result.cancelled || result.submitted do focused^ = false
		}
	}
	state, _ := entry(
		ctx,
		r,
		string(buf[:used^]),
		focused^,
		c,
		hint,
		font,
		kind,
		id = id,
		limit = len(buf),
		buffer = raw_data(buf),
	)
	if state.pressed {
		focused^ = true
		if id != 0 do ctx.focus = id
	}
	return
}

search :: proc(
	ctx: ^Context,
	r: headless.Rect,
	buf: []u8,
	used: ^int,
	focus: ^bool,
	c: ^headless.Caret,
	hint: string,
	font: ^Font = nil,
	keys := true,
) -> (
	state: headless.Interaction,
	changed: bool,
) {
	p := &ctx.theme.palette
	if ctx.reader != nil do headless.describe(ctx, .Search, hint != "" ? hint : "Search")
	state = headless.pressable(ctx, r.x, r.y, r.w, r.h)
	if ctx.input.mouse_pressed || state.pressed do focus^ = state.pressed
	if keys do changed = headless.search_keys(ctx.input, buf, used, focus, c).changed
	state.focused = focus^
	if ctx.reader != nil {
		headless.read_editor(ctx, c, raw_data(buf), .Text, len(buf))
		headless.read_edit(ctx, string(buf[:used^]), c.at, c.mark, focus^)
	}
	headless.direction_field(
		ctx,
		string(buf[:used^]),
		c.at,
		focus^,
		state.pressed,
	)
	if state.pressed &&
	   ctx.input.mouse_pressed &&
	   used^ > 0 &&
	   ctx.input.press_x > r.x + r.w - 34 {
		for &v in buf[:used^] do v = 0
		used^, c^, changed = 0, {}, true
	}
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		p[.Field],
		6,
		1,
		focus_border(ctx, r.x, r.y, state.hovered, focus^),
	)
	mid := r.y + r.h * 0.5
	x := r.x + 12
	if font != nil && r.w >= 96 {
		size: f32 = r.h >= 40 ? 13 : 11
		top := mid - size * 0.5 - 2
		push_rect(
			ctx,
			x,
			top,
			size,
			size,
			p[.Field],
			size * 0.5,
			1.5,
			p[.Secondary],
		)
		stroke(
			ctx,
			x + size - 2,
			top + size - 2,
			x + size + 3,
			top + size + 3,
			p[.Secondary],
		)
		x += r.h >= 40 ? 34 : 24
	}
	right := r.x + r.w
	if used^ > 0 {
		icon(
			ctx,
			.Close,
			right - 19,
			mid,
			p[.Secondary],
			p[.Field],
		)
		right -= 26
	}
	entry_content(
		ctx,
		{x, r.y, right - x - 12, r.h},
		string(buf[:used^]),
		focus^,
		c,
		focus^ ? "" : hint,
		font,
		.Text,
	)
	return
}

// Select a range for the caller's copy or lookup action.
selectable_text :: proc(
	ctx: ^Context,
	r: headless.Rect,
	text: string,
	c: ^headless.Caret,
	font: ^Font = nil,
) -> string {
	headless.sync_caret(c, text)
	d := headless.drag(ctx, r, &c.dragging)
	if d.active {
		if d.started do headless.set_caret(c, entry_hit(ctx, font, text, ctx.input.press_x - r.x, width = r.w))
		headless.set_caret(
			c,
			entry_hit(
				ctx,
				font,
				text,
				clamp(d.x - r.x, 0, r.w),
				width = r.w,
			),
			true,
		)
	} else if ctx.input.mouse_pressed do c.mark = c.at
	entry_line(ctx, r, text, 0, c, font, true, false, false)
	a, b := headless.selection(c)
	return text[a:b]
}
