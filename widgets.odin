package skjar

import "core:math"
import "headless"

button :: proc(
	ctx: ^Context,
	x, y, w, h: f32,
	label: string,
	primary: bool = false,
	active: bool = false,
	id: u64 = 0,
	font: ^Font = nil,
	quiet := false,
	enabled := true,
	hovered: ^bool = nil,
) -> bool {
	p := &ctx.theme.palette
	state := headless.pressable(
		&ctx.frame,
		x,
		y,
		w,
		h,
		enabled ? id : 0,
	)
	if hovered != nil do hovered^ = state.hovered
	if !enabled do state = {}
	if quiet {
		highlight(
			ctx,
			x,
			y,
			w,
			h,
			state.hovered || state.focused,
			active,
			identity = id,
		)
		caption(
			ctx,
			font,
			x,
			y,
			w,
			h,
			label,
			enabled ? p[.Text] : p[.Muted],
		)
		return state.pressed
	}

	hot := reaction(ctx, x, y, .Hover, state.hovered, id)
	on := reaction(ctx, x, y, .Select, active, id)
	bg, border, fg: u32
	radius, edge := f32(4), f32(1)
	press: f32
	if font != nil {
		radius = 5
		press = reaction(
			ctx,
			x,
			y,
			.Press,
			state.pressed ||
			state.hovered && ctx.input.mouse_down,
			id,
		)
	}
	if primary {
		bg = mix_colour(p[.Accent], p[.Accent_Hover], hot)
		fg = p[.On_Accent]
		border = p[.Accent_Hover]
		if font != nil do edge = 0
	} else if font != nil {
		bg = mix_colour(
			mix_colour(p[.Chip], p[.Hover], hot),
			p[.Selection],
			on,
		)
		border = mix_colour(p[.Border], p[.Outline], hot)
		fg = p[.Text]
	} else {
		bg = mix_colour(
			mix_colour(p[.Chip], p[.Chip_Hover], hot),
			p[.Accent_Tint],
			on,
		)
		border = mix_colour(
			mix_colour(p[.Border], p[.Outline], hot),
			p[.Accent],
			on,
		)
		fg = mix_colour(p[.Secondary], p[.Text], max(on, hot))
	}
	if state.focused {
		border = primary ? p[.On_Accent] : p[.Accent]
		edge = 1
	}
	push_rect(
		ctx,
		x + press,
		y + press,
		w - 2 * press,
		h - 2 * press,
		bg,
		radius,
		edge,
		border,
	)
	caption(
		ctx,
		font,
		x,
		y + press,
		w,
		h,
		label,
		enabled ? fg : p[.Muted],
	)
	return state.pressed
}

@(private)
caption :: proc(
	ctx: ^Context,
	font: ^Font,
	x, y, w, h: f32,
	label: string,
	color: u32,
) {
	if font != nil {
		push_line(
			ctx,
			font,
			x + w * 0.5,
			y + h * 0.5 + 5,
			label,
			color,
			align = .Center,
		)
	} else {
		push_text(
			ctx,
			x + (w - measure_text(ctx.font, label)) * 0.5,
			y + (h - ctx.font.cell_h) * 0.5,
			label,
			color,
		)
	}
}

checkbox :: proc(
	ctx: ^Context,
	x, y, size: f32,
	checked: bool,
	overridden: bool = false,
	id: u64 = 0,
	mixed := false,
) -> bool {
	p := &ctx.theme.palette
	state := headless.pressable(
		&ctx.frame,
		x - 3,
		y - 3,
		size + 6,
		size + 6,
		id,
	)

	on := reaction(ctx, x, y, .Check, checked || mixed, id)
	hot := reaction(ctx, x, y, .Hover, state.hovered, id)
	tint := overridden ? p[.Override] : p[.Accent]
	bg := mix_colour(p[.Field], tint, on)
	border := mix_colour(p[.Scroll_Thumb], p[.Secondary], hot)
	border = mix_colour(border, tint, overridden ? 1 : on)
	if state.focused do border = p[.Text]
	push_rect(
		ctx,
		x,
		y,
		size,
		size,
		bg,
		radius = 3,
		border_w = 1,
		border_hex = border,
	)
	if mixed {
		push_rect(
			ctx,
			x + size * 0.23,
			y + size * 0.42,
			size * 0.54,
			size * 0.16,
			p[.On_Accent],
			1,
		)
	} else if on > 0 {
		// Scale the inner mark inside its fixed hit target.
		mark_col := p[.On_Accent]
		pad := (size - (size - 8) * on) / 2
		push_rect(
			ctx,
			x + pad,
			y + pad,
			size - pad * 2,
			size - pad * 2,
			mark_col,
			radius = 1.5,
		)
	}
	return state.pressed
}

badge :: proc(
	ctx: ^Context,
	x, y: f32,
	w, h: f32,
	label: string,
	fg_hex: u32,
	bg_hex: u32,
) {
	push_rect(ctx, x, y, w, h, bg_hex, radius = 3)
	caption(ctx, nil, x, y, w, h, label, fg_hex)
}

toggle_knob :: proc(
	ctx: ^Context,
	x, y: f32,
	on: bool,
	width := f32(33),
	h := f32(17),
) {
	p := &ctx.theme.palette
	t := reaction(ctx, x, y, .Switch, on)
	push_rect(
		ctx,
		x,
		y,
		width,
		h,
		mix_colour(p[.Border], p[.Accent], t),
		h / 2,
		1,
		mix_colour(p[.Muted], p[.Accent], t),
	)
	push_rect(
		ctx,
		x + 2 + (width - h) * t,
		y + 2,
		h - 4,
		h - 4,
		mix_colour(p[.Secondary], p[.On_Accent], t),
		(h - 4) / 2,
	)
}

column_edge :: proc(
	ctx: ^Context,
	d: ^headless.Column_Drag,
	id: int,
	offset: ^i16,
	default_x, low, high, y: f32,
) -> (
	x: f32,
	over, changed: bool,
) {
	active: bool
	x, over, changed, active = headless.column_edge(
		&ctx.frame,
		d,
		id,
		offset,
		default_x,
		low,
		high,
		y,
	)
	p := &ctx.theme.palette
	amount := reaction(
		ctx,
		default_x,
		y,
		.Divider,
		active || over && !d.active,
	)
	if active do amount = 1
	push_rect(
		ctx,
		x - 8 - amount,
		y + 11 - 5 * amount,
		1 + amount,
		17 + 10 * amount,
		mix_colour(p[.Border], p[.Accent], amount),
		1,
	)
	return
}

SCROLL_W :: 17

scroll_area :: proc(
	ctx: ^Context,
	s: ^headless.Scroll,
	target: ^int,
	x, y, w, h: f32,
	total: int,
) -> int {
	current, bar := headless.scroll_area(
		&ctx.frame,
		s,
		target,
		x,
		y,
		w,
		h,
		total,
		SCROLL_W,
	)
	if bar.track == 0 do return current
	p := &ctx.theme.palette
	hot := reaction(ctx, x + w - 9, y, .Hover, bar.hover)
	width := 3 + hot * 3
	push_rect(
		ctx,
		x + w - 9,
		y + 9,
		width,
		bar.track,
		p[.Scroll_Track],
		2,
	)
	push_rect(
		ctx,
		x + w - 9,
		y + 9 + bar.position,
		width,
		bar.thumb,
		mix_colour(p[.Scroll_Thumb], p[.Scroll_Hover], hot),
		2,
	)
	return current
}

chevron :: proc(
	ctx: ^Context,
	x, y: f32,
	color: u32,
	down := false,
) {
	if down {
		stroke(ctx, x, y, x + 4, y + 4, color)
		stroke(ctx, x + 4, y + 4, x + 8, y, color)
	} else {
		stroke(ctx, x, y, x + 5, y + 5, color)
		stroke(ctx, x + 5, y + 5, x, y + 10, color)
	}
}

disclosure :: proc(
	ctx: ^Context,
	x, mid: f32,
	expanded: bool,
	tint: u32,
	id := u64(0),
) {
	t := reaction(ctx, x, mid, .Expand, expanded, id)
	if t <= 0 {
		chevron(ctx, x + 1, mid - 5, tint)
	} else if t >= 1 {
		chevron(ctx, x, mid - 2, tint, down = true)
	} else {
		c, s :=
			math.cos(t * math.PI / 2), math.sin(t * math.PI / 2)
		end := x + 4 + c * 2.5
		y := mid + s * 2.5
		for side in ([2]f32{-1, 1}) {
			stroke(
				ctx,
				end,
				y,
				end - 5 * c + 4 * side * s,
				y - 5 * s - 4 * side * c,
				tint,
			)
		}
	}
}

// Hover and selection have separate tracks. Moving the pointer away
// never clears a selected row or the active tab underneath it.
highlight :: proc(
	ctx: ^Context,
	x, y, w, h: f32,
	over: bool,
	on := false,
	radius := f32(5),
	identity := u64(0),
	opacity := u8(255),
) {
	hot := reaction(ctx, x, y, .Hover, over, identity)
	chosen := reaction(ctx, x, y, .Select, on, identity)
	amount := max(hot, chosen)
	if amount > 0 do push_rect(ctx, x, y, w, h, mix_colour(ctx.theme.palette[.Hover], ctx.theme.palette[.Selection], chosen), radius, alpha = u8(amount * f32(opacity)))
}

focus_border :: proc(
	ctx: ^Context,
	x, y: f32,
	over, focus: bool,
) -> u32 {
	p := &ctx.theme.palette
	hot := reaction(ctx, x, y, .Hover, over)
	active := reaction(ctx, x, y, .Focus, focus)
	return mix_colour(
		mix_colour(p[.Border], p[.Muted], hot),
		p[.Accent],
		active,
	)
}

scroll_rows :: proc(
	ctx: ^Context,
	motion: ^headless.Scroll,
	target: ^int,
	x, y, w, h: f32,
	stride, count: int,
) -> (
	first, end: int,
	top: f32,
) {
	offset := scroll_area(
		ctx,
		motion,
		target,
		x,
		y,
		w,
		h,
		stride * count,
	)
	first, end, top = headless.visible_rows(
		offset,
		h,
		stride,
		count,
	)
	top += y
	return
}

// Single-line editing with the cursor at the end. Keep the focused
// flag and UTF-8 bytes in the caller's state, including across frames.
field :: proc(
	ctx: ^Context,
	r: headless.Rect,
	buf: []u8,
	used: ^int,
	focused: ^bool,
	hint: string,
) -> (
	changed: bool,
) {
	_, hit := headless.hit_rect(&ctx.frame, r.x, r.y, r.w, r.h)
	input := ctx.input
	if input.mouse_pressed do focused^ = hit
	if focused^ {
		if !input.ctrl_down do changed = headless.insert(buf, used, headless.input_text(input))
		for key in headless.input_keys(input) {
			#partial switch key {
			case .Enter, .Escape, .Tab:
				focused^ = false
			case .Delete, .Backspace:
				clear_all := input.ctrl_down || key == .Delete
				changed |= headless.edit(
					buf,
					used,
					clear_all ? .A : key,
					clear_all,
				)
			}
		}
	}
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
		focused^ ? p[.Accent] : p[.Border],
	)
	y := r.y + (r.h - ctx.font.cell_h) * 0.5 + ctx.font.ascent
	field_text(
		ctx,
		nil,
		r.x + 10,
		y,
		r.w - 22,
		string(buf[:used^]),
		focused^,
		hint = focused^ ? "" : hint,
	)
	return
}

// Search shares the field's caret and clipping. The application owns
// the query and decides when to handle shortcuts and refresh results.
search :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value, hint: string,
	focus: ^bool,
	font: ^Font = nil,
) -> (
	state: headless.Interaction,
	cleared: bool,
) {
	p := &ctx.theme.palette
	state = headless.pressable(&ctx.frame, r.x, r.y, r.w, r.h)
	if ctx.input.mouse_pressed do focus^ = state.pressed
	state.focused = focus^
	cleared =
		state.pressed &&
		value != "" &&
		ctx.input.press_x > r.x + r.w - 34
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
	label := cleared ? "" : value
	right := r.x + r.w
	if label != "" {
		caption(
			ctx,
			font,
			right - 34,
			r.y,
			30,
			r.h,
			"×",
			p[.Secondary],
		)
		right -= 26
	}
	y :=
		font == nil ? mid - ctx.font.cell_h * 0.5 + ctx.font.ascent : mid + 5
	field_text(
		ctx,
		font,
		x,
		y,
		right - x - 12,
		label,
		focus^,
		cursor = len(label),
		hint = focus^ ? "" : hint,
	)
	return
}

// The header owns all widths. Rows only read the resulting spans.
// Column IDs are consecutive, starting at zero. Offsets belong to
// the caller and are written only on reset or release.
columns :: proc(
	ctx: ^Context,
	drag: ^headless.Column_Drag,
	offsets: []i16,
	x, y, width: f32,
	active: bit_set[$C],
	start: ^int,
	minimum, weight, floor: [C]f32,
	pager: f32,
	base: int = 0,
) -> (
	cols: headless.Columns(C),
	over, changed: bool,
) {
	cols.previous, cols.next = -1, -1
	pin := C(0)
	visible := active - {pin}
	need := minimum[pin]
	for col in visible do need += minimum[col]
	if need <= width || C(start^) not_in visible do start^ = 0
	end := x + width - (need > width ? pager : 0)
	room := end - x - minimum[pin]
	sum := weight[pin]
	last := pin
	reserve: f32
	// Account for the header data before placing any children.
	first, second := -1, -1
	for col in visible {
		if int(col) < start^ {
			cols.previous = int(col)
			continue
		}
		if first < 0 do first = int(col)
		else if second < 0 do second = int(col)
		if minimum[col] > room && last != pin {
			cols.next = second
			break
		}
		cols.width[col] = minimum[col]
		last = col
		reserve += floor[col]
		room -= minimum[col]
		sum += weight[col]
	}
	cols.width[pin] = minimum[pin]
	natural, left := x, x
	for col in C {
		if cols.width[col] == 0 do continue
		cols.x[col] = left
		natural +=
			cols.width[col] +
			(sum > 0 ? weight[col] * room / sum : 0)
		if col != pin do reserve -= floor[col]
		if col == last {
			left = end
		} else {
			hot, moved: bool
			left, hot, moved = column_edge(
				ctx,
				drag,
				base + int(col),
				&offsets[int(col)],
				math.round(natural),
				left + floor[col],
				end - reserve,
				y,
			)
			over |= hot
			changed |= moved
		}
		cols.width[col] = max(1, left - cols.x[col])
	}
	return
}

chip :: proc(
	ctx: ^Context,
	r: headless.Rect,
	font: ^Font,
	value: string,
	selected: bool,
	enabled := true,
	align: Align = .Center,
) -> headless.Interaction {
	p := &ctx.theme.palette
	state := headless.pressable(
		&ctx.frame,
		r.x,
		r.y,
		r.w,
		r.h,
		0,
	)
	if !enabled do state = {}
	fill := control_fill(
		ctx,
		r.x,
		r.y,
		p[.Chip],
		state.hovered,
		selected,
		p[.Hover],
	)
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		fill,
		5,
		1,
		selected ? p[.Accent] : p[.Border],
	)
	pad := align == .Center ? f32(5) : 12
	x :=
		align == .Center ? r.x + r.w * 0.5 : align == .Right ? r.x + r.w - pad : r.x + pad
	push_line(
		ctx,
		font,
		x,
		r.y + r.h * 0.5 + 5,
		value,
		selected ? p[.Accent] : enabled ? p[.Text] : p[.Muted],
		max_w = max(1, r.w - pad * 2),
		align = align,
	)
	return state
}

slider :: proc(
	ctx: ^Context,
	x, y, w: f32,
	fraction: f32,
	grab: bool,
) -> (
	value: f32,
	changed: bool,
) {
	k := clamp(fraction, 0, 1)
	if w <= 0 do return k, false
	over, hit := headless.hit_rect(&ctx.frame, x, y - 9, w, 21)
	push_rect(ctx, x, y, w, 4, ctx.theme.palette[.Border], 2)
	push_rect(
		ctx,
		x,
		y,
		w * k,
		4,
		ctx.theme.palette[.Accent],
		2,
	)
	if over || grab do push_rect(ctx, x + w * k - 5, y - 3, 10, 10, ctx.theme.palette[.Accent], 5)
	if hit || grab || over && ctx.input.mouse_pressed do return clamp((ctx.input.mouse_x - x) / w, 0, 1), true
	return k, false
}


// Compose a label with a value, disclosure or switch. No nested
// layout, per-row clip or allocation. The parent specifies the row.
Accessory :: enum {
	Value,
	More,
	Switch,
}

option :: proc(
	ctx: ^Context,
	r: headless.Rect,
	font, small: ^Font,
	title, detail: string,
	accessory: Accessory = .Value,
	on := false,
	enabled := true,
) -> headless.Interaction {
	p := &ctx.theme.palette
	state := headless.pressable(
		&ctx.frame,
		r.x - 8,
		r.y,
		r.w + 16,
		r.h,
		0,
	)
	hot := state.hovered && enabled
	selected := on && accessory == .Value
	highlight(
		ctx,
		r.x - 8,
		r.y,
		r.w + 16,
		r.h,
		hot,
		selected,
		selected ? 4 : 5,
	)
	y := r.y + r.h * 0.5 + 5
	width := r.w
	switch accessory {
	case .Switch:
		toggle_knob(
			ctx,
			r.x + r.w - 34,
			r.y + r.h * 0.5 - 8,
			on,
		)
		width -= 46
	case .Value, .More:
		more := accessory == .More
		if more {
			width -= 21
			if enabled do chevron(ctx, r.x + r.w - 9, y - 10, hot ? p[.Accent] : p[.Muted])
		}
		if detail != "" {
			reserve := min(
				width * 0.54,
				measure_line(font, title) + 8,
			)
			available := max(1, width - reserve - 4)
			part, used := tail(ctx, detail, available, small)
			push_line(
				ctx,
				small,
				r.x + width - used,
				y,
				part,
				more && hot ? p[.Accent] : p[.Secondary],
			)
			width -= used + 12
		}
	}
	ink :=
		selected ? p[.Accent] : enabled ? p[.Text] : p[.Muted]
	push_line(
		ctx,
		font,
		r.x,
		y,
		title,
		ink,
		max_w = max(1, width),
	)
	state.pressed &= enabled
	return state
}
