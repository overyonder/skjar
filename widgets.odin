package skjar

import "core:math"
import "headless"

button_xy :: proc(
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
	if ctx.reader != nil do headless.describe(ctx, .Button, label, active)
	state := headless.pressable(
		&ctx.frame,
		x,
		y,
		w,
		h,
		id,
		enabled,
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
	title: string,
	color: u32,
) {
	label(
		ctx,
		{x + 3, y, w - 6, h},
		title,
		color,
		font,
		.Center,
	)
}

checkbox_xy :: proc(
	ctx: ^Context,
	x, y, size: f32,
	checked: bool,
	overridden: bool = false,
	id: u64 = 0,
	mixed := false,
	enabled := true,
) -> bool {
	if ctx.reader != nil {
		headless.describe(ctx, .Check, "Check", checked, mixed = mixed)
	}
	state := headless.pressable(
		&ctx.frame,
		x - 3,
		y - 3,
		size + 6,
		size + 6,
		id,
		enabled,
	)

	checkbox_mark(ctx, x, y, size, checked, mixed, state, id, overridden)
	return state.pressed
}

// Checkmarks inside another control are just paint. Registering
// them as checkboxes creates a second, unusable reader target.
@(private)
checkbox_mark :: proc(
	ctx: ^Context, x, y, size: f32,
	checked: bool, mixed := false,
	state := headless.Interaction{}, id: u64 = 0,
	overridden := false,
) {
	p := &ctx.theme.palette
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
}

badge :: proc(
	ctx: ^Context,
	x, y: f32,
	w, h: f32,
	label: string,
	fg_hex: u32,
	bg_hex: u32,
	font: ^Font = nil,
	alpha := u8(255),
) {
	push_rect(
		ctx,
		x,
		y,
		w,
		h,
		bg_hex,
		radius = 3,
		alpha = alpha,
	)
	caption(ctx, font, x, y, w, h, label, fg_hex)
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

SCROLL_W :: headless.SCROLL_W

scroll_area :: proc(
	ctx: ^Context,
	s: ^headless.Scroll,
	target: ^int,
	x, y, w, h: f32,
	total: int,
	axis: headless.Axis = .Vertical,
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
		axis = axis,
	)
	draw_scrollbar(ctx, {x, y, w, h}, bar, axis, SCROLL_W)
	return current
}

// Clip children to view. Subtract x and y from their local
// positions or feed each offset directly to visible_rows.
scroll_pane :: proc(
	ctx: ^Context,
	pane: ^headless.Scroll_Pane,
	r: headless.Rect,
	width, height: int,
) -> (
	view: headless.Rect,
	x, y: int,
) {
	horizontal, vertical: headless.Scrollbar
	view, x, y, horizontal, vertical = headless.scroll_pane(
		ctx,
		pane,
		r,
		width,
		height,
	)
	draw_scrollbar(
		ctx,
		{r.x, r.y, view.w, r.h},
		horizontal,
		.Horizontal,
		r.h - view.h,
	)
	draw_scrollbar(
		ctx,
		{r.x, r.y, r.w, view.h},
		vertical,
		.Vertical,
		r.w - view.w,
	)
	return
}

@(private = "file")
draw_scrollbar :: proc(
	ctx: ^Context,
	r: headless.Rect,
	bar: headless.Scrollbar,
	axis: headless.Axis,
	gutter: f32,
) {
	if bar.track == 0 do return
	p := &ctx.theme.palette
	vertical := axis == .Vertical
	pad := ((vertical ? r.h : r.w) - bar.track) * 0.5
	inset := min(9, gutter, vertical ? r.w : r.h)
	left, top :=
		vertical ? r.x + r.w - inset : r.x + pad,
		vertical ? r.y + pad : r.y + r.h - inset
	hot := reaction(ctx, left, top, .Hover, bar.hover)
	width := min(inset, 3 + hot * 3)
	tint := mix_colour(p[.Scroll_Thumb], p[.Scroll_Hover], hot)
	if vertical {
		push_rect(
			ctx,
			left,
			top,
			width,
			bar.track,
			p[.Scroll_Track],
			2,
		)
		push_rect(
			ctx,
			left,
			top + bar.position,
			width,
			bar.thumb,
			tint,
			2,
		)
	} else {
		push_rect(
			ctx,
			left,
			top,
			bar.track,
			width,
			p[.Scroll_Track],
			2,
		)
		push_rect(
			ctx,
			left + bar.position,
			top,
			bar.thumb,
			width,
			tint,
			2,
		)
	}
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

// Pair a horizontal strip with independently virtualised rows.
scroll_columns :: proc(
	ctx: ^Context,
	s: ^headless.Scroll,
	r: headless.Rect,
	extra: int,
	initial := 0,
	pinned: f32 = 0,
) -> int {
	dx, bar := headless.scroll_columns(ctx, s, r, extra, initial, pinned)
	draw_scrollbar(ctx, r, bar, .Horizontal, SCROLL_W)
	return dx
}

// The header owns all widths. Rows only read the resulting spans.
// Column IDs are consecutive, starting at zero. Offsets belong to
// the caller and are written only on reset or release. Pass a horizontal
// scroll and the table height to pan the columns after the pinned one.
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
	right_offsets := false,
	horizontal: ^headless.Scroll = nil,
	height: f32 = 0,
) -> (
	cols: headless.Columns(C),
	over, changed: bool,
) {
	cols.previous, cols.next = -1, -1
	pin := C(0)
	visible := active - {pin}
	need := minimum[pin]
	for col in visible do need += minimum[col]
	scrolling := horizontal != nil && need > width
	if horizontal != nil && !scrolling do horizontal^ = {}
	if horizontal != nil || need <= width || C(start^) not_in visible do start^ = 0
	end := x + (scrolling ? need : width - (need > width ? pager : 0))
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
		if minimum[col] > room && last != pin && pager > 0 && !scrolling {
			cols.next = second
			break
		}
		cols.width[col] = minimum[col]
		last = col
		reserve += floor[col]
		room -= minimum[col]
		sum += weight[col]
	}
	// Resolve a shared edge as each new column starts. Offsets
	// can belong to either neighbour when a column disappears.
	scroll_x: int
	previous := pin
	cols.x[pin] = x
	unit := sum > 0 ? room / sum : 0
	floor_sum := reserve + floor[pin]
	scale :=
		floor_sum > 0 ? clamp((end - x) / floor_sum, 0, 1) : 1
	natural := x + minimum[pin] + weight[pin] * unit
	for col in visible {
		if cols.width[col] == 0 do continue
		index := right_offsets ? int(col) - 1 : int(previous)
		left := cols.x[previous]
		want := math.round(natural)
		lo := min(end, left + scale * floor[previous])
		hi := end - scale * reserve
		if scrolling && previous == pin do hi = min(hi, x + max(floor[pin], width * 0.6))
		edge := clamp(want, lo, max(lo, hi))
		if drag != nil {
			shift: f32
			if scrolling && previous != pin {
				shift = f32(scroll_x)
				fixed := cols.width[pin]
				headless.push_clip(ctx, x + fixed, y, width - fixed, 40)
			}
			defer if scrolling && previous != pin do headless.pop_clip(ctx)
			hot, moved: bool
			edge, hot, moved = column_edge(
				ctx,
				drag,
				base + index,
				&offsets[index],
				want - shift,
				lo - shift,
				hi - shift,
				y,
			)
			edge += shift
			over |= hot
			changed |= moved
		}
		if scrolling && previous == pin {
			scroll_x = scroll_columns(
				ctx,
				horizontal,
				{edge, y, x + width - edge, height},
				int(need) - int(width),
				pinned = edge - x,
			)
		}
		cols.width[previous] = max(0, edge - left)
		cols.x[col] = edge
		natural += minimum[col] + weight[col] * unit
		reserve -= floor[col]
		previous = col
	}
	cols.width[previous] = max(0, end - cols.x[previous])
	if scrolling {
		for col in visible do cols.x[col] -= f32(scroll_x)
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
	if ctx.reader != nil do headless.describe(ctx, .Button, value, selected)
	state := headless.pressable(
		&ctx.frame,
		r.x,
		r.y,
		r.w,
		r.h,
		0,
		enabled,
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
	if ctx.reader != nil {
		headless.describe(ctx, accessory == .Switch ? .Check : .Button, title, on, detail)
	}
	state := headless.pressable(
		&ctx.frame,
		r.x - 8,
		r.y,
		r.w + 16,
		r.h,
		0,
		enabled,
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
				text_width(ctx, title, font) + 8,
			)
			available := max(1, width - reserve - 4)
			part, used := tail(ctx, detail, available, small)
			label(
				ctx,
				{r.x + width - used, r.y, used + 1, r.h},
				part,
				more && hot ? p[.Accent] : p[.Secondary],
				small,
			)
			width -= used + 12
		}
	}
	ink :=
		selected ? p[.Accent] : enabled ? p[.Text] : p[.Muted]
	label(ctx, {r.x, r.y, width, r.h}, title, ink, font)
	state.pressed &= enabled
	return state
}
