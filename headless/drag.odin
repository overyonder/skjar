package headless

import "core:math"

// A press starts a drag inside the current clip. Keep following
// it outside the clip, including a release in the same frame.
Drag :: struct {
	x, y:                         f32,
	active, started, ended, over: bool,
}

drag :: proc(ctx: ^Frame, r: Rect, held: ^bool) -> (d: Drag) {
	d.over, d.started = hit_rect(ctx, r.x, r.y, r.w, r.h)
	inp := ctx.input
	if d.over && inp.touch_drag != nil do inp.touch_drag^ = true
	d.active = d.started || held^
	if !d.active do return
	d.ended = inp.mouse_released || !inp.mouse_down
	held^ = !d.ended
	if inp.mouse_released {
		d.x, d.y = inp.release_x, inp.release_y
	} else if d.started {
		d.x, d.y = inp.press_x, inp.press_y
	} else {
		d.x, d.y = inp.mouse_x, inp.mouse_y
	}
	return
}

// Normalised position. A vertical scale increases upwards.
fraction :: #force_inline proc(
	r: Rect,
	axis: Axis,
	x, y: f32,
) -> f32 {
	if axis == .Horizontal do return r.w > 0 ? clamp((x - r.x) / r.w, 0, 1) : 0
	return r.h > 0 ? clamp(1 - (y - r.y) / r.h, 0, 1) : 0
}

// Return a destination index on release. Keep the source
// order intact while dragging, including across scrolls.
Reorder :: struct {
	from, to: int,
	held:     bool,
}

reorder :: proc(
	ctx: ^Frame,
	s: ^Reorder,
	area: Rect,
	top, stride: f32,
	count: int,
	first := 0,
) -> (
	drop: bool,
) {
	if count <= 0 || stride <= 0 || s.held && s.from >= count {
		s.held = false
		return false
	}
	d := drag(ctx, area, &s.held)
	if !d.active do return false
	if d.started {
		s.from = first + int((ctx.input.press_y - top) / stride)
		if ctx.input.press_y < top || s.from >= count {
			s.held = false
			return false
		}
	}
	if pressed(ctx.input, .Escape) {
		s.held = false
		return false
	}
	s.to = clamp(
		first + int(math.floor((d.y - top) / stride)),
		0,
		count - 1,
	)
	return d.ended && s.from != s.to
}

// Move without allocating a second collection.
move_item :: proc(items: []$T, source, target: int) {
	if source == target do return
	temp := items[source]
	if source < target do copy(items[source:target], items[source + 1:target + 1])
	else do copy(items[target + 1:source + 1], items[target:source])
	items[target] = temp
}
