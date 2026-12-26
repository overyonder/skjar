package skjar

import "headless"

Button_Style :: enum {
	Normal,
	Primary,
	Quiet,
}

button :: proc {
	button_xy,
	button_rect,
	button_cell,
}

@(private)
button_rect :: #force_inline proc(
	f: ^Frame,
	bounds: Rect,
	title: string,
	style: Button_Style = .Normal,
	id: u64 = 0,
	enabled := true,
) -> bool {
	r := bounds
	return button_xy(
		f,
		r.x,
		r.y,
		r.w,
		r.h,
		title,
		style == .Primary,
		id = control_id(f, id),
		quiet = style == .Quiet,
		enabled = enabled,
	)
}

@(private)
button_cell :: #force_inline proc(
	c: ^Layout,
	title: string,
	style: Button_Style = .Normal,
	id: u64 = 0,
	enabled := true,
	width: f32 = 120,
	height: f32 = 36,
) -> bool {
	return button_rect(
		c.f,
		cell(c, width, height),
		title,
		style,
		id,
		enabled,
	)
}

Editor :: struct($N: int) {
	buffer:  [N]u8,
	used:    int,
	caret:   headless.Caret,
	focused: bool,
}

value :: #force_inline proc(e: ^Editor($N)) -> string {
	return string(e.buffer[:e.used])
}

field :: proc {
	field_buffer,
	field_rect,
	field_cell,
}

@(private)
field_rect :: #force_inline proc(
	f: ^Frame,
	r: Rect,
	e: ^Editor($N),
	hint: string = "",
	id: u64 = 0,
	kind: headless.Entry = .Text,
) -> headless.Edit {
	return field_buffer(
		f,
		r,
		e.buffer[:],
		&e.used,
		&e.focused,
		&e.caret,
		hint,
		kind = kind,
		id = control_id(f, id),
	)
}

@(private)
field_cell :: #force_inline proc(
	c: ^Layout,
	e: ^Editor($N),
	hint: string = "",
	id: u64 = 0,
	kind: headless.Entry = .Text,
	width: f32 = 200,
	height: f32 = 36,
) -> headless.Edit {
	return field_rect(
		c.f,
		cell(c, width, height),
		e,
		hint,
		id,
		kind,
	)
}

checkbox :: proc {
	checkbox_xy,
	checkbox_rect,
	checkbox_cell,
}

@(private)
checkbox_rect :: proc(
	f: ^Frame,
	r: Rect,
	title: string,
	checked: ^bool,
	id: u64 = 0,
) -> bool {
	if f.reader != nil do headless.describe(f, .Check, title, checked^)
	state := headless.pressable(
		f,
		r.x,
		r.y,
		r.w,
		r.h,
		control_id(f, id),
	)
	if state.pressed do checked^ = !checked^
	side := min(18, r.w, r.h)
	checkbox_mark(f, r.x, r.y + (r.h - side) / 2, side, checked^)
	ink :=
		state.hovered || state.focused ? Tag.Accent : Tag.Text
	label(
		f,
		{r.x + side + 10, r.y, r.w - side - 10, r.h},
		title,
		f.theme.palette[ink],
	)
	return state.pressed
}

@(private)
checkbox_cell :: #force_inline proc(
	c: ^Layout,
	title: string,
	checked: ^bool,
	id: u64 = 0,
	width: f32 = 180,
	height: f32 = 28,
) -> bool {
	return checkbox_rect(
		c.f,
		cell(c, width, height),
		title,
		checked,
		id,
	)
}

slider :: proc {
	slider_at,
	slider_rect,
	slider_cell,
}

@(private)
slider_rect :: proc(
	f: ^Frame,
	r: Rect,
	title: string,
	v: ^f32,
	id: u64 = 0,
	step: f32 = 0.05,
) -> bool {
	key := control_id(f, id)
	label_area, bar := headless.partition(
		r,
		.Horizontal,
		min(160, r.w * 0.4),
	)
	bar = headless.inset(bar, 6, 0)
	dragging := f.dragging == key
	before := v^
	if f.reader != nil do headless.describe(f, .Slider, title)
	changed, over := slider_at(
		f,
		bar,
		v,
		&dragging,
		step = step,
	)
	if dragging do f.dragging = key
	else if f.dragging == key do f.dragging = 0
	if changed do f.focus = key
	if headless.visible_rect(f, r.x, r.y, r.w, r.h) {
		append(&f.tab_order, key)
		if f.focus == key && f.directions == nil {
			for k in headless.input_keys(f.input) {
				if k == .Left do v^ = max(0, v^ - step)
				if k == .Right do v^ = min(1, v^ + step)
			}
		}
	}
	ink := over || f.focus == key ? Tag.Accent : Tag.Text
	label(f, label_area, title, f.theme.palette[ink])
	f.animating |= before != v^
	return before != v^
}

@(private)
slider_cell :: #force_inline proc(
	c: ^Layout,
	title: string,
	v: ^f32,
	id: u64 = 0,
	step: f32 = 0.05,
	width: f32 = 220,
	height: f32 = 28,
) -> bool {
	return slider_rect(
		c.f,
		cell(c, width, height),
		title,
		v,
		id,
		step,
	)
}

focus :: #force_inline proc(f: ^Frame, id: u64) {
	f.focus = id
}
