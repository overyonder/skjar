package skjar

import "core:math"
import "core:time"
import "gpu"
import "headless"

circle :: #force_inline proc(
	ctx: ^Context,
	x, y, radius: f32,
	ink: u32,
	border: f32 = 0,
	outline: u32 = 0,
) {
	push_rect(
		ctx,
		x - radius,
		y - radius,
		2 * radius,
		2 * radius,
		ink,
		radius,
		border,
		outline,
	)
}

// One instance, with channel values interpolated in sRGB.
gradient :: proc(
	ctx: ^Context,
	r: headless.Rect,
	first, last: u32,
	axis: headless.Axis = .Horizontal,
) {
	if r.w <= 0 || r.h <= 0 do return
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {r.x, r.y, r.w, r.h},
			uv = {
				f32(int(axis == .Horizontal)),
				f32(int(axis == .Vertical)),
				0,
				0,
			},
			color = gpu.pack_hex(first),
			border_color = gpu.pack_hex(last),
			flags = gpu.QUAD_FLAG_GRADIENT,
			clip_index = headless.current_clip_idx(&ctx.frame),
		},
	)
}

// Turns run clockwise from twelve o'clock. One instance per
// arc, irrespective of sweep, radius or output scale.
arc :: proc(
	ctx: ^Context,
	x, y, radius, width, start, turns: f32,
	ink: u32,
) {
	if turns <= 0 || width <= 0 || radius <= 0 do return
	ax, ay := math.sincos(start * math.TAU)
	bx, by := math.sincos((start + min(turns, 1)) * math.TAU)
	append(
		&ctx.quads,
		gpu.UI_Quad {
			rect = {
				x - radius,
				y - radius,
				2 * radius,
				2 * radius,
			},
			uv = {ax, -ay, bx, -by},
			color = gpu.pack_hex(ink),
			corner_radius = min(width, radius),
			border_width = turns >= 1 ? 2 : turns > 0.5 ? 1 : 0,
			flags = gpu.QUAD_FLAG_ARC,
			clip_index = headless.current_clip_idx(&ctx.frame),
		},
	)
}

spinner :: proc(
	ctx: ^Context,
	x, y, radius: f32,
	width := f32(2),
) {
	start: f32
	if !ctx.reduced_motion {
		period :: 880 * time.Millisecond
		start =
			f32(time.tick_diff({}, ctx.now) % period) /
			f32(period)
		ctx.animating = true
	}
	arc(
		ctx,
		x,
		y,
		radius,
		width,
		start,
		0.72,
		ctx.theme.palette[.Accent],
	)
}

progress_ring :: proc(
	ctx: ^Context,
	x, y, radius, width, fraction: f32,
) {
	arc(
		ctx,
		x,
		y,
		radius,
		width,
		0,
		1,
		ctx.theme.palette[.Border],
	)
	arc(
		ctx,
		x,
		y,
		radius,
		width,
		0,
		fraction,
		ctx.theme.palette[.Accent],
	)
}

skeleton :: proc(
	ctx: ^Context,
	r: headless.Rect,
	radius := f32(4),
) {
	p := &ctx.theme.palette
	ink := p[.Border]
	if !ctx.reduced_motion {
		period :: 1500 * time.Millisecond
		phase :=
			f32(time.tick_diff({}, ctx.now) % period) /
			f32(period)
		ink = mix_colour(
			p[.Border],
			p[.Hover],
			abs(2 * phase - 1),
		)
		ctx.animating = true
	}
	push_rect(ctx, r.x, r.y, r.w, r.h, ink, radius)
}

// Bounded forward differences for a cubic stroke. No recursion,
// tessellation buffer or extra pipeline.
bezier :: proc(
	ctx: ^Context,
	a, b, c, d: [2]f32,
	ink: u32,
	width := f32(1.7),
	segments := 12,
) {
	assert(segments > 0)
	h := 1 / f32(segments)
	u := 3 * (b - a) * h
	v := 3 * (a - 2 * b + c) * h * h
	w := (d - a + 3 * (b - c)) * h * h * h
	delta, second := u + v + w, 2 * v + 6 * w
	p := a
	for i in 0 ..< segments {
		q := i + 1 == segments ? d : p + delta
		stroke(ctx, p.x, p.y, q.x, q.y, ink, width)
		p = q
		delta += second
		second += 6 * w
	}
}

// Fill below a polyline down to `bottom` with a vertical fade to clear.
area :: proc(
	ctx: ^Context,
	points: [][2]f32,
	bottom: f32,
	ink: u32,
	alpha := u8(64),
) {
	if len(points) < 2 do return
	top := bottom
	for point in points do top = min(top, point.y)
	height := bottom - top
	if height <= 0 do return
	clip := headless.current_clip_idx(&ctx.frame)
	top_color := gpu.pack_hex(ink, alpha)
	bottom_color := gpu.pack_hex(ink, 0)
	for i in 1 ..< len(points) {
		a, b := points[i - 1], points[i]
		if a.x > b.x do a, b = b, a
		w := b.x - a.x
		if w <= 0 do continue
		append(
			&ctx.quads,
			gpu.UI_Quad {
				rect = {a.x, top, w, height},
				uv = {
					0,
					1,
					clamp((a.y - top) / height, 0, 1),
					clamp((b.y - top) / height, 0, 1),
				},
				color = top_color,
				border_color = bottom_color,
				flags = gpu.QUAD_FLAG_GRADIENT,
				clip_index = clip,
			},
		)
	}
}

polyline :: proc(
	ctx: ^Context,
	points: [][2]f32,
	ink: u32,
	width := f32(1.7),
) {
	for i in 1 ..< len(points) {
		a, b := points[i - 1], points[i]
		stroke(ctx, a.x, a.y, b.x, b.y, ink, width)
	}
}

Plot :: enum {
	Line,
	Bars,
	Area,
}

// Supply the visible samples and their domain. Group dense
// series upstream when a single pixel represents many points.
plot :: proc(
	ctx: ^Context,
	r: headless.Rect,
	values: []f32,
	low, high: f32,
	ink: u32,
	kind: Plot = .Line,
	width := f32(1.7),
	alpha := u8(64),
) {
	if len(values) == 0 || r.w <= 0 || r.h <= 0 || high <= low do return
	k := r.h / (high - low)
	dx := r.w / f32(max(1, len(values) - int(kind != .Bars)))
	x, y := r.x, r.y
	bottom := r.y + r.h
	baseline := bottom - (clamp(f32(0), low, high) - low) * k
	if kind == .Area && len(values) >= 2 {
		top := baseline
		for value in values {
			ny := bottom - (clamp(value, low, high) - low) * k
			top = min(top, ny)
		}
		height := baseline - top
		if height > 0 {
			clip := headless.current_clip_idx(&ctx.frame)
			top_color := gpu.pack_hex(ink, alpha)
			bottom_color := gpu.pack_hex(ink, 0)
			px, py := r.x, bottom - (clamp(values[0], low, high) - low) * k
			for i in 1 ..< len(values) {
				nx := r.x + f32(i) * dx
				ny := bottom - (clamp(values[i], low, high) - low) * k
				append(
					&ctx.quads,
					gpu.UI_Quad {
						rect = {px, top, nx - px, height},
						uv = {
							0,
							1,
							clamp((py - top) / height, 0, 1),
							clamp((ny - top) / height, 0, 1),
						},
						color = top_color,
						border_color = bottom_color,
						flags = gpu.QUAD_FLAG_GRADIENT,
						clip_index = clip,
					},
				)
				px, py = nx, ny
			}
		}
	}
	for value, i in values {
		nx := r.x + f32(i) * dx
		ny := bottom - (clamp(value, low, high) - low) * k
		if kind == .Bars {
			push_rect(
				ctx,
				nx,
				min(ny, baseline),
				dx * 0.85,
				abs(baseline - ny),
				ink,
			)
		} else if i > 0 {
			stroke(ctx, x, y, nx, ny, ink, width)
		} else if len(values) == 1 {
			circle(ctx, nx, ny, width / 2, ink)
		}
		x, y = nx, ny
	}
}

// Two fractions share one track, leaving the unclassified portion visible.
balance_bar :: proc(
	ctx: ^Context,
	r: headless.Rect,
	positive, negative: f32,
) {
	if r.w <= 0 || r.h <= 0 do return
	p := &ctx.theme.palette
	radius := min(r.w, r.h) * 0.5
	push_rect(ctx, r.x, r.y, r.w, r.h, p[.Border], radius)
	lo := negative > 0 ? radius : 0
	left :=
		positive > 0 ? clamp(positive * r.w, radius, r.w - lo) : 0
	if left > 0 do push_rect(ctx, r.x, r.y, left, r.h, p[.Confirmed], radius)
	if negative > 0 {
		width := clamp(negative * r.w, radius, r.w - left)
		push_rect(
			ctx,
			r.x + r.w - width,
			r.y,
			width,
			r.h,
			p[.Excluded],
			radius,
		)
	}
}
