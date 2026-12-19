package headless

// The parent supplies the box, gaps and total weight. No children
// are registered or measured. Fixed extents can be reserved up front.
Axis  :: enum {
	Horizontal,
	Vertical,
}
Strip :: struct {
	area:      Rect,
	axis:      Axis,
	gap, unit: f32,
}

inset :: #force_inline proc(r: Rect, x, y: f32) -> Rect {
	return {
		r.x + x,
		r.y + y,
		max(0, r.w - 2 * x),
		max(0, r.h - 2 * y),
	}
}

strip :: #force_inline proc(
	area: Rect,
	axis: Axis,
	count: int,
	gap: f32 = 0,
	fixed: f32 = 0,
	weight: f32 = 0,
) -> Strip {
	span := axis == .Horizontal ? area.w : area.h
	room := max(0, span - fixed - f32(max(0, count - 1)) * gap)
	total := weight > 0 ? weight : f32(max(count, 1))
	return {area, axis, gap, room / total}
}

// Each call consumes one cell from the left or top. A fixed
// cell has weight zero. The last edge cannot overshoot the box.
take :: #force_inline proc(
	s: ^Strip,
	weight: f32 = 1,
	fixed: f32 = 0,
) -> Rect {
	r := s.area
	size := max(0, fixed + weight * s.unit)
	if s.axis == .Horizontal {
		r.w = min(r.w, size)
		s.area.x += r.w + s.gap
		s.area.w = max(0, s.area.w - r.w - s.gap)
	} else {
		r.h = min(r.h, size)
		s.area.y += r.h + s.gap
		s.area.h = max(0, s.area.h - r.h - s.gap)
	}
	return r
}

centered :: #force_inline proc(
	area: Rect,
	width, height: f32,
) -> Rect {
	w := clamp(width, 0, area.w)
	h := clamp(height, 0, area.h)
	return {
		area.x + (area.w - w) * 0.5,
		area.y + (area.h - h) * 0.5,
		w,
		h,
	}
}

// An equal-width grid permits direct access to the first visible item.
cell :: #force_inline proc(
	x, y, width, height: f32,
	columns, index: int,
	gap: f32,
) -> Rect {
	pitch := (width + gap) / f32(columns)
	return {
		x + f32(index % columns) * pitch,
		y + f32(index / columns) * (height + gap),
		max(0, pitch - gap),
		height,
	}
}

// Minimums and weights describe the header only. Columns excluded
// from this page have zero width. The first column stays pinned.
Columns :: struct($C: typeid) {
	x, width:       [C]f32,
	previous, next: int,
}
