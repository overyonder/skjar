package skjar

import "core:math"
import "headless"

@(private)
track :: proc(
	ctx: ^Context,
	r: headless.Rect,
	axis: headless.Axis,
	lo, hi: f32,
	thumbs: int,
) {
	p := &ctx.theme.palette
	x, y := r.x + r.w / 2, r.y + r.h / 2
	if axis == .Horizontal {
		a, b := r.x + r.w * lo, r.x + r.w * hi
		push_rect(ctx, r.x, y - 2, r.w, 4, p[.Border], 2)
		push_rect(ctx, a, y - 2, b - a, 4, p[.Accent], 2)
		if thumbs > 0 do circle(ctx, b, y, 5, p[.Accent])
		if thumbs > 1 do circle(ctx, a, y, 5, p[.Accent])
	} else {
		a, b := r.y + r.h * (1 - hi), r.y + r.h * (1 - lo)
		push_rect(ctx, x - 2, r.y, 4, r.h, p[.Border], 2)
		push_rect(ctx, x - 2, a, 4, b - a, p[.Accent], 2)
		if thumbs > 0 do circle(ctx, x, a, 5, p[.Accent])
		if thumbs > 1 do circle(ctx, x, b, 5, p[.Accent])
	}
}

// The rectangle is the hit area. A held thumb continues to
// follow the pointer after it leaves the track.
slider_at :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: ^f32,
	held: ^bool,
	axis: headless.Axis = .Horizontal,
	quiet := false,
	step := f32(0.05),
	id: u64 = 0,
	steps: ^int = nil,
) -> (
	dragged, over: bool,
) {
	if steps != nil do steps^ = 0
	d := headless.drag(ctx, r, held)
	if d.active do value^ = headless.fraction(r, axis, d.x, d.y)
	if ctx.reader != nil {
		d.active |= headless.read_slider(ctx, r, value, id)
	}
	tabbable := id != 0 && headless.visible_rect(ctx, r.x, r.y, r.w, r.h)
	if tabbable {
		append(&ctx.tab_order, id)
		if d.active do ctx.focus = id
	}
	keyboard := tabbable && ctx.directions == nil && ctx.traversal == nil
	focused := keyboard && ctx.focus == id
	if step > 0 {
		n := headless.direction_adjust(ctx, r, axis)
		if focused || (keyboard && ctx.tab_count > 0) {
			for k, i in headless.input_keys(ctx.input) {
				if headless.key_focus(ctx, i) != id do continue
				if axis == .Horizontal {
					n += int(k == .Right) - int(k == .Left)
				} else {
					n += int(k == .Up) - int(k == .Down)
				}
			}
		}
		if n != 0 {
			// Let a stepped control retain its native precision.
			if steps != nil && !d.active do steps^ = n
			value^ = clamp(value^ + f32(n) * step, 0, 1)
			d.active = true
			ctx.animating = true
		}
	}
	if ctx.reader != nil {
		headless.read_level(ctx, value^, focused, d.active)
	}
	track(
		ctx,
		r,
		axis,
		0,
		clamp(value^, 0, 1),
		int(!quiet || d.over || d.active || focused),
	)
	if focused do focus_ring(ctx, r)
	return d.active, d.over
}

Range_Drag :: struct {
	held, upper: bool,
}

range_slider :: proc(
	ctx: ^Context,
	r: headless.Rect,
	low, high: ^f32,
	s: ^Range_Drag,
	axis: headless.Axis = .Horizontal,
) -> bool {
	d := headless.drag(ctx, r, &s.held)
	if d.started {
		at := headless.fraction(
			r,
			axis,
			ctx.input.press_x,
			ctx.input.press_y,
		)
		s.upper =
			at > (low^ + high^) / 2 || low^ == 0 && high^ == 0
	}
	if d.active {
		value := headless.fraction(r, axis, d.x, d.y)
		if s.upper do high^ = max(low^, value)
		else do low^ = min(high^, value)
	}
	track(ctx, r, axis, low^, high^, 2)
	return d.active
}

dial :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: ^f32,
	held: ^bool,
) -> bool {
	d := headless.drag(ctx, r, held)
	x, y := r.x + r.w / 2, r.y + r.h / 2
	radius := min(r.w, r.h) * 0.5
	if d.active && (d.x != x || d.y != y) {
		angle := math.atan2(d.x - x, y - d.y)
		value^ = clamp(0.5 + angle / (math.TAU * 0.75), 0, 1)
	}
	p := &ctx.theme.palette
	arc(ctx, x, y, radius, 3, -0.375, 0.75, p[.Border])
	arc(
		ctx,
		x,
		y,
		radius,
		3,
		-0.375,
		0.75 * clamp(value^, 0, 1),
		p[.Accent],
	)
	return d.active
}
