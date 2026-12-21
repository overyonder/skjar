package headless

import "core:math"

// The physical buffer, glyph advances and row metrics stay fixed. One
// inverse transform covers layout, the pointer and clip coordinates.
ZOOM_STOPS := [?]int {
	70,
	80,
	90,
	100,
	110,
	125,
	140,
	150,
	175,
	200,
}

Zoom :: struct {
	percent: int,
	scale:   f32,
	carry:   f32,
}

step_zoom :: proc(ctx: ^Frame, steps: int) {
	z := &ctx.zoom
	if z.percent == 0 do z.percent = 100
	if steps == 0 {
		z.percent = 100
		return
	}
	for stop, i in ZOOM_STOPS {
		if stop == z.percent {
			z.percent =
				ZOOM_STOPS[clamp(i + steps, 0, len(ZOOM_STOPS) - 1)]
			break
		}
	}
}

update_zoom :: proc(
	ctx: ^Frame,
	input: ^Input,
	wheel := true,
) -> bool {
	z := &ctx.zoom
	if z.percent == 0 do z.percent = 100
	if input.zoom_reset do step_zoom(ctx, 0)
	steps := input.zoom_steps
	input.zoom_reset, input.zoom_steps = false, 0
	if input.ctrl_down && wheel && input.scroll_y != 0 {
		if input.direct_scroll {
			z.carry -= input.scroll_y / 48
			steps += int(z.carry)
			z.carry -= f32(int(z.carry))
		} else {
			steps += input.scroll_y > 0 ? -1 : 1
		}
		input.scroll_y = 0
	} else if !input.ctrl_down {
		z.carry = 0
	}
	if steps != 0 do step_zoom(ctx, steps)
	scale := f32(z.percent) / 100
	if scale == z.scale do return false
	z.scale = scale
	return true
}

// Pan and zoom a surface about the pointer. A known content extent
// keeps its outer edges on screen, including after a window resize.
Pan :: struct {
	zoom, dx, dy, grab_x, grab_y: f32,
	panning:                      bool,
	pane:                         Scroll_Pane,
	limits:                       [2]f32,
}

// Both free canvases and bounded viewers grab the content, never a gutter.
pan_gesture :: proc(ctx: ^Frame, g: ^Pan, r: Rect, wheel := true) {
	x, y, w, h := r.x, r.y, r.w, r.h
	input := ctx.input
	if g.zoom <= 0 do g.zoom = 1
	here, hit := hit_rect(ctx, x, y, w, h)
	if wheel && here && input.scroll_y != 0 {
		old := g.zoom
		g.zoom = clamp(
			old *
			math.pow(f32(1.12), -clamp(input.scroll_y, -4, 4)),
			0.2,
			12,
		)
		x0, y0 :=
			input.mouse_x -
			(x + w / 2),
			input.mouse_y -
			(y + h / 2)
		g.dx = x0 - (x0 - g.dx) * g.zoom / old
		g.dy = y0 - (y0 - g.dy) * g.zoom / old
	}
	if hit do g.panning, g.grab_x, g.grab_y = true, input.mouse_x - g.dx, input.mouse_y - g.dy
	if !input.mouse_down do g.panning = false
	if g.panning {
		g.dx, g.dy = input.mouse_x - g.grab_x, input.mouse_y - g.grab_y
		set_cursor(ctx, .Grabbing)
	}
}

pan :: proc(
	ctx: ^Frame,
	g: ^Pan,
	x, y, w, h: f32,
	base_w := f32(0),
	base_h := f32(0),
) {
	pan_gesture(ctx, g, {x, y, w, h})
	if d := ctx.directions; d != nil && !g.panning {
		g.dx -= d.scroll.x
		g.dy -= d.scroll.y
		d.scroll = {}
	}
	lx :=
		base_w > 0 ? max(0, base_w * g.zoom - w) * 0.5 : w * g.zoom * 0.5
	ly :=
		base_h > 0 ? max(0, base_h * g.zoom - h) * 0.5 : h * g.zoom * 0.5
	g.dx = clamp(g.dx, -lx, lx)
	g.dy = clamp(g.dy, -ly, ly)
}

// Resolve a pan and zoom interaction against the original,
// unscaled content bounds. The parent chooses the clipping area.
viewport :: proc(
	ctx: ^Frame,
	g: ^Pan,
	r: Rect,
	width, height: f32,
) -> Rect {
	pan(ctx, g, r.x, r.y, r.w, r.h, width, height)
	w, h := width * g.zoom, height * g.zoom
	return {
		r.x + (r.w - w) / 2 + g.dx,
		r.y + (r.h - h) / 2 + g.dy,
		w,
		h,
	}
}
