package skjar

import "headless"

Frame :: Context
Rect   :: headless.Rect
Input  :: headless.Input
Key    :: headless.Key
Cursor :: headless.Cursor

set_cursor :: headless.set_cursor

// Slots are just bounds paired with a draw destination. Layout is a
// cursor, never a pointer to a parent or a collection of children.
Slot :: struct {
	f:            ^Frame,
	using bounds: Rect,
}

Layout :: struct {
	f:           ^Frame,
	using strip: headless.Strip,
	using state: headless.Interaction,
}

@(private)
layout :: #force_inline proc(
	parent: $P,
	axis: headless.Axis,
	padding, gap, width, height: f32,
	count: int,
	weight, fixed: f32,
) -> Layout {
	slot: Slot
	when P == ^Frame {
		slot = {parent, {0, 0, parent.width, parent.height}}
	} else when P == ^Layout {
		if width == 0 && height == 0 do slot = rest(parent)
        else do slot = take(parent, width = width, height = height)
	} else {
		#assert(P == Slot)
		slot = parent
	}
	area := slot.bounds
    if padding != 0 do area = headless.inset(area, padding, padding)
	return {
		f = slot.f,
		strip = headless.strip(
			area,
			axis,
			count,
			gap,
			fixed,
			weight,
		),
	}
}

column :: #force_inline proc(
	parent: $P,
	padding: f32 = 0,
	gap: f32 = 0,
	width: f32 = 0,
	height: f32 = 0,
	count := 0,
	weight: f32 = 0,
	fixed: f32 = 0,
) -> Layout {
	return layout(
		parent,
		.Vertical,
		padding,
		gap,
		width,
		height,
		count,
		weight,
		fixed,
	)
}

row :: proc {
	row_at,
	row_layout,
	visible_row,
}

@(private)
row_layout :: #force_inline proc(
	parent: $P,
	padding: f32 = 0,
	gap: f32 = 0,
	width: f32 = 0,
	height: f32 = 0,
	count := 0,
	weight: f32 = 0,
	fixed: f32 = 0,
) -> Layout {
	return layout(
		parent,
		.Horizontal,
		padding,
		gap,
		width,
		height,
		count,
		weight,
		fixed,
	)
}

// The parent axis chooses the fixed extent. Width zero consumes a
// zero-width cell. Only rest takes the unreserved part of the strip.
take :: #force_inline proc(
	c: ^Layout,
	weight: f32 = 0,
	width: f32 = 0,
	height: f32 = 0,
) -> Slot {
	fixed := c.axis == .Horizontal ? width : height
	return {c.f, headless.take(&c.strip, weight, fixed)}
}

rest :: #force_inline proc(c: ^Layout) -> Slot {
	r := c.area
	c.area = {}
	return {c.f, r}
}

@(private)
cell :: #force_inline proc(c: ^Layout, w, h: f32) -> Rect {
	return headless.take(
		&c.strip,
		0,
		c.axis == .Horizontal ? w : h,
	)
}

// IDs in the upper half are available for automatic controls. Give
// repeated or conditional controls their own stable nonzero IDs.
@(private)
control_id :: #force_inline proc(f: ^Frame, id: u64) -> u64 {
	if id != 0 do return id
	f.sequence += 1
	return (1 << 63) | f.sequence
}

List :: struct {
	using view:  headless.List,
	selected_id: u64,
}

Visible_Rows :: struct {
	using visible: Rows,
	f:             ^Frame,
	list:          ^List,
	moved:         bool,
}

rows :: proc {
	rows_at,
	layout_rows,
}

@(private)
layout_rows :: proc(
	c: ^Layout,
	list: ^List,
	count: int,
	height := 40,
	columns := 1,
) -> (
	v: Visible_Rows,
) {
	slot := rest(c)
	f := slot.f
	v.f, v.list = f, list
	if columns == 1 &&
	   (f.focus == 0 || f.focus == list.selected_id) {
		for key in headless.input_keys(f.input) {
			v.moved |= headless.move(
				&list.view,
				key,
				count,
				height,
				slot.h,
			)
		}
	}
	v.visible = rows_at(
		f,
		&list.view,
		slot.bounds,
		count,
		height,
		columns,
	)
	r := v.area
	headless.push_clip(f, r.x, r.y, r.w, r.h)
	return
}

@(private)
visible_row :: proc(
	v: ^Visible_Rows,
	i: int,
	id: u64,
	gap: f32 = 12,
	padding: f32 = 8,
	style: Row_Style = .Striped,
) -> Layout {
	assert(id != 0 && i >= v.first && i < v.end)
	r := row_rect(&v.visible, i)
	l, f := v.list, v.f
	if v.moved && i == l.selected {
		l.selected_id, f.focus = id, id
	}
	selected := l.selected_id == id
	state := row_at(f, r, i, selected, style, id = id)
	if state.pressed do l.selected_id = id
	if selected || state.pressed do l.selected = i
	return {
		f,
		headless.strip(
			headless.inset(r, padding, 0),
			.Horizontal,
			0,
			gap,
		),
		state,
	}
}

end_rows :: #force_inline proc(v: ^Visible_Rows) {
	headless.pop_clip(v.f)
}
