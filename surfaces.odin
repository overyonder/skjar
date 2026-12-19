package skjar

import "headless"

// Text may use the default fixed cell or a baked face.
text_width :: #force_inline proc(
	ctx: ^Context,
	text: string,
	font: ^Font = nil,
) -> f32 {
	return(
		text == "" ? 0 : font == nil ? measure_text(ctx.font, text) : measure_line(font, text) \
	)
}

// Place a single line within known bounds. Return whether
// the caller needs a tooltip to expose the whole value.
label :: proc(
	ctx: ^Context,
	r: headless.Rect,
	text: string,
	ink: u32,
	font: ^Font = nil,
	align: Align = .Left,
) -> bool {
	if text == "" do return false
	if r.w <= 0 || r.h <= 0 do return true
	x := r.x
	if font != nil {
		if align == .Center do x += r.w / 2
		if align == .Right do x += r.w
		_, clipped := push_line(
			ctx,
			font,
			x,
			r.y + r.h / 2 + 5,
			text,
			ink,
			max_w = r.w,
			align = align,
		)
		return clipped
	}
	if align != .Left {
		w := min(r.w, measure_text(ctx.font, text))
		if align == .Center do x += (r.w - w) / 2
		if align == .Right do x += r.w - w
	}
	return push_text(
		ctx,
		x,
		r.y + (r.h - ctx.font.cell_h) / 2,
		text,
		ink,
		r.w,
	)
}

separator :: #force_inline proc(
	ctx: ^Context,
	r: headless.Rect,
	ink: Tag = .Border,
) {
	push_rect(ctx, r.x, r.y, r.w, r.h, ctx.theme.palette[ink])
}

Edge :: enum {
	None,
	Top,
	Right,
	Bottom,
	Left,
}

// Fill a panel and return the inset area for its content.
// A single edge is useful for pinned bars and sidebars.
panel :: proc(
	ctx: ^Context,
	r: headless.Rect,
	fill: Tag = .Panel,
	edge: Edge = .None,
	padding: f32 = 0,
	radius: f32 = 0,
	border: f32 = 0,
) -> headless.Rect {
	p := &ctx.theme.palette
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		p[fill],
		radius,
		border,
		p[.Border],
	)
	switch edge {
	case .None:
	case .Top:
		separator(ctx, {r.x, r.y, r.w, 1})
	case .Bottom:
		separator(ctx, {r.x, r.y + r.h - 1, r.w, 1})
	case .Left:
		separator(ctx, {r.x, r.y, 1, r.h})
	case .Right:
		separator(ctx, {r.x + r.w - 1, r.y, 1, r.h})
	}
	return headless.inset(r, padding, padding)
}

// Partition a toolbar, navigation rail or footer in draw order.
bar :: proc(
	ctx: ^Context,
	r: headless.Rect,
	edge: Edge,
	count: int,
	gap: f32 = 0,
	fixed: f32 = 0,
	weight: f32 = 0,
	padding: f32 = 0,
	fill: Tag = .Panel,
) -> headless.Strip {
	body := panel(ctx, r, fill, edge, padding)
	axis: headless.Axis =
		edge == .Left || edge == .Right ? .Vertical : .Horizontal
	return headless.strip(body, axis, count, gap, fixed, weight)
}

group_box :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title: string,
	font: ^Font = nil,
	padding := f32(12),
	heading := f32(34),
) -> headless.Rect {
	body := panel(
		ctx,
		r,
		padding = padding,
		radius = 5,
		border = 1,
	)
	label(
		ctx,
		{body.x, r.y, body.w, heading},
		title,
		ctx.theme.palette[.Text],
		font,
	)
	separator(ctx, {r.x, r.y + heading - 1, r.w, 1})
	body.y += heading
	body.h = max(0, body.h - heading)
	return body
}

card :: proc(
	ctx: ^Context,
	r: headless.Rect,
	selected := false,
	id: u64 = 0,
	radius := f32(6),
	fill: Tag = .Panel,
) -> headless.Interaction {
	state := headless.pressable(ctx, r.x, r.y, r.w, r.h, id)
	p := &ctx.theme.palette
	on := selected || state.pressed
	bg := control_fill(
		ctx,
		r.x,
		r.y,
		p[fill],
		state.hovered,
		on,
		p[.Hover],
		id,
	)
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		bg,
		radius,
		1,
		on || state.focused || state.hovered ? p[.Accent] : p[.Border],
	)
	return state
}

// Status takes precedence if the summary cannot fit beside it.
status_bar :: proc(
	ctx: ^Context,
	r: headless.Rect,
	summary, status: string,
	font: ^Font = nil,
	compact: string = "",
) {
	panel(ctx, r, .Panel, .Top)
	a := headless.inset(r, 14, 0)
	text := summary
	w := text_width(ctx, text, font)
	if w > a.w && compact != "" {
		text = compact
		w = text_width(ctx, text, font)
	}
	p := &ctx.theme.palette
	if status != "" &&
	   w + 26 + text_width(ctx, status, font) > a.w + 2 {
		label(ctx, a, status, p[.Text], font)
		return
	}
	label(ctx, a, text, p[.Secondary], font)
	a.x += w + 26
	a.w -= w + 24
	label(ctx, a, status, p[.Text], font)
}
