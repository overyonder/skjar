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
) -> bool {
	p := &ctx.theme.palette
	state := headless.pressable(&ctx.frame, x, y, w, h, id)

	hot := reaction(ctx, x, y, .Hover, state.hovered, id)
	on := reaction(ctx, x, y, .Select, active, id)
	bg := mix_colour(
		mix_colour(p[.Chip], p[.Chip_Hover], hot),
		p[.Accent_Tint],
		on,
	)
	border := mix_colour(
		mix_colour(p[.Border], p[.Outline], hot),
		p[.Accent],
		on,
	)
	fg := mix_colour(p[.Secondary], p[.Text], max(on, hot))
	if state.focused do border = p[.Accent]
	if primary {
		bg = mix_colour(p[.Accent], p[.Accent_Hover], hot)
		border =
			state.focused ? p[.On_Accent] : p[.Accent_Hover]
		fg = p[.On_Accent]
	}
	push_rect(
		ctx,
		x,
		y,
		w,
		h,
		bg,
		radius = 4,
		border_w = 1,
		border_hex = border,
	)
	tw := measure_text(ctx.font, label)
	tx := x + (w - tw) * 0.5
	ty := y + (h - ctx.font.cell_h) * 0.5
	push_text(ctx, tx, ty, label, fg)
	return state.pressed
}

checkbox :: proc(
	ctx: ^Context,
	x, y, size: f32,
	checked: bool,
	overridden: bool = false,
	id: u64 = 0,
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

	on := reaction(ctx, x, y, .Check, checked, id)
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
	if on > 0 {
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
	tw := measure_text(ctx.font, label)
	tx := x + (w - tw) * 0.5
	ty := y + (h - ctx.font.cell_h) * 0.5
	push_text(ctx, tx, ty, label, fg_hex)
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
