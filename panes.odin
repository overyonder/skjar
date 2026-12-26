package skjar

import "core:math"
import "headless"

Split :: struct {
	offset, grab: f32,
	held:         bool,
}

// A signed offset follows the parent's responsive default.
// Reserve a real gap so neither pane can paint over the handle.
split_pane :: proc(
	ctx: ^Context,
	r: headless.Rect,
	axis: headless.Axis,
	s: ^Split,
	preferred: f32,
	first_min: f32 = 0,
	last_min: f32 = 0,
) -> (
	first, last: headless.Rect,
) {
	horizontal := axis == .Horizontal
	extent := horizontal ? r.w : r.h
	gap := min(extent, 7)
	lo := clamp(first_min, 0, extent - gap)
	hi := max(lo, extent - last_min - gap)
	size := clamp(preferred + s.offset, lo, hi)
	_, rest := headless.partition(r, axis, size)
	handle, _ := headless.partition(rest, axis, gap)
	d := headless.drag(ctx, handle, &s.held)
	if d.started {
		s.grab =
			(horizontal ? ctx.input.press_x - r.x : ctx.input.press_y - r.y) -
			size
	}
	if d.started && ctx.input.press_ctrl {
		s^ = {}
		size = clamp(preferred, lo, hi)
	} else if d.active {
		cursor := horizontal ? d.x - r.x : d.y - r.y
		size = clamp(math.round(cursor - s.grab), lo, hi)
		s.offset = size - preferred
	}
	first, rest = headless.partition(r, axis, size)
	handle, last = headless.partition(rest, axis, gap)
	weight := d.active || d.over ? f32(2) : 1
	ink: Tag = d.active ? .Accent : d.over ? .Outline : .Border
	if horizontal do handle = headless.centered(handle, weight, handle.h)
	else do handle = headless.centered(handle, handle.w, weight)
	separator(ctx, handle, ink)
	return
}

@(private)
edge_axis :: proc(
	edge: Edge,
) -> (
	axis: headless.Axis,
	far: bool,
	inside: Edge,
) {
	switch edge {
	case .Left:
		return .Horizontal, false, .Right
	case .Right:
		return .Horizontal, true, .Left
	case .Top:
		return .Vertical, false, .Bottom
	case .Bottom:
		return .Vertical, true, .Top
	case .None:
		return .Horizontal, false, .None
	}
	return
}

// Draw a fixed drawer and return the remaining viewport.
// An overlay can use this same rectangle to clip its background.
drawer :: proc(
	ctx: ^Context,
	r: headless.Rect,
	edge: Edge,
	size: f32,
	fill: Tag = .Panel,
) -> (
	body, rest: headless.Rect,
) {
	axis, far, border := edge_axis(edge)
	body, rest = headless.partition(r, axis, size, far)
	panel(ctx, body, fill, border)
	return
}

Dock :: struct {
	edge:   Edge,
	moving: bool,
}

// Drag the title to dock against the nearest edge. Every
// panel consumes one strip. State contains no child tree.
dock :: proc(
	ctx: ^Context,
	r: headless.Rect,
	s: ^Dock,
	title: string,
	size: f32,
	font: ^Font = nil,
) -> (
	body, rest: headless.Rect,
) {
	if s.edge == .None do s.edge = .Left
	body, rest = drawer(ctx, r, s.edge, size)
	header, content := headless.partition(body, .Vertical, 32)
	d := headless.drag(ctx, header, &s.moving)
	p := &ctx.theme.palette
	label(
		ctx,
		headless.inset(header, 12, 0),
		title,
		d.over || d.active ? p[.Accent] : p[.Text],
		font,
	)
	separator(
		ctx,
		{header.x, header.y + header.h - 1, header.w, 1},
	)
	if d.active {
		l, t, right, bottom :=
			d.x -
			r.x,
			d.y -
			r.y,
			r.x +
			r.w -
			d.x,
			r.y +
			r.h -
			d.y
		nearest := min(l, t, right, bottom)
		edge: Edge =
			nearest == l ? .Left : nearest == right ? .Right : nearest == t ? .Top : .Bottom
		if d.ended {
			s.edge = edge
			ctx.animating = true
		} else {
			axis, far, _ := edge_axis(edge)
			target, _ := headless.partition(r, axis, 3, far)
			separator(ctx, target, .Accent)
		}
	}
	return content, rest
}

navigation_item :: proc(
	ctx: ^Context,
	r: headless.Rect,
	on: bool,
	title: string,
	font: ^Font = nil,
	mark: Icon = .None,
	flash := false,
	id: u64 = 0,
	notify := false,
) -> (
	a: Action,
) {
	p := &ctx.theme.palette
	if ctx.reader != nil do headless.describe(ctx, .Tab, title != "" ? title : icon_name[int(mark)], on)
	a.state = headless.pressable(ctx, r.x, r.y, r.w, r.h, id)
	hot := a.hovered || a.focused
	a.ink =
		on || flash || notify ? p[.Accent] : hot ? p[.Text] : p[.Secondary]
	a.fill =
		flash ? p[.Selection] : control_fill(ctx, r.x, r.y, p[.Sidebar], hot, on, p[.Chip], id)
	push_rect(ctx, r.x, r.y, r.w, r.h, a.fill, 6)
	icon(ctx, mark, r.x + 22, r.y + r.h / 2, a.ink, a.fill)
	if notify do circle(ctx, r.x + 30, r.y + r.h / 2 - 10, 6.5, p[.Accent], 2, a.fill)
	if title != "" do label(ctx, {r.x + 46, r.y, r.w - 50, r.h}, title, a.ink, font)
	return
}
