package skjar

import "headless"

// Fixed-height tables, lists, trees and grids all visit the
// same half-open row range. The caller owns the data.
Rows :: struct {
	area:        headless.Rect,
	top, stride: f32,
	first, end:  int,
	cols:        int,
}

rows_at :: proc(
	ctx: ^Context,
	list: ^headless.List,
	r: headless.Rect,
	count, stride: int,
	cols := 1,
	reserve := false,
) -> (
	v: Rows,
) {
	assert(cols > 0 && stride > 0)
	lines := (max(0, count) + cols - 1) / cols
	first, end, y := scroll_rows(
		ctx,
		&list.motion,
		&list.scroll,
		r.x,
		r.y,
		r.w,
		r.h,
		stride,
		lines,
	)
	area := r
	if reserve || lines * stride > int(r.h) do area.w = max(0, r.w - SCROLL_W)
	return {
		area,
		y,
		f32(stride),
		first * cols,
		min(count, end * cols),
		cols,
	}
}

// Supply an absolute item index inside [first,end).
row_rect :: #force_inline proc(
	v: ^Rows,
	i: int,
	gap: f32 = 0,
) -> headless.Rect {
	if v.cols == 1 do return {v.area.x, v.top + f32(i - v.first) * v.stride, v.area.w, v.stride - gap}
	return headless.cell(
		v.area.x,
		v.top,
		v.area.w,
		v.stride - gap,
		v.cols,
		i - v.first,
		gap,
	)
}

grouped_rows :: proc(
	ctx: ^Context,
	list: ^headless.List,
	r: headless.Rect,
	groups: []headless.Section,
	layout: ^headless.Section_Layout,
	stack: []int,
) -> headless.Sections {
	first, end, _ := scroll_rows(
		ctx,
		&list.motion,
		&list.scroll,
		r.x,
		r.y,
		r.w,
		r.h,
		1,
		layout.total,
	)
	area := r
	area.w = max(0, r.w - SCROLL_W)
	return headless.sections(
		layout,
		groups,
		area,
		first,
		end,
		stack,
	)
}

Row_Style :: enum {
	Plain,
	Striped,
	Ruled,
	Raised,
}

// Hit testing, selection and paint agree even on a partial row.
// Caller-owned selection can include a range or a set.
row_at :: proc(
	ctx: ^Context,
	r: headless.Rect,
	index: int,
	selected: bool,
	style: Row_Style = .Plain,
	gutter: f32 = 0,
	id: u64 = 0,
	enabled := true,
) -> headless.Interaction {
	state: headless.Interaction
	if enabled || ctx.reader != nil {
		state = headless.pressable(ctx, r.x, r.y, r.w, r.h, id, enabled)
		if !enabled do state = {}
	}
	p := &ctx.theme.palette
	over := state.hovered || state.focused
	on := selected || state.pressed
	key := id != 0 ? id : u64(index)
	switch style {
	case .Plain:
		highlight(
			ctx,
			r.x,
			r.y,
			r.w,
			r.h,
			over,
			on,
			identity = key,
		)
	case .Striped, .Raised:
		base :=
			style == .Raised ? p[.Panel] : index % 2 == 0 ? p[.Canvas] : p[.Alternate]
		bg := control_fill(
			ctx,
			r.x,
			r.y,
			base,
			over,
			on,
			p[.Hover],
			key,
		)
		push_rect(ctx, r.x, r.y, r.w, r.h, bg)
	case .Ruled:
		hot := reaction(ctx, r.x, r.y, .Hover, over, key)
		active := reaction(ctx, r.x, r.y, .Select, on, key)
		if active > 0 || hot > 0 {
			bg := mix_colour(p[.Chip], p[.Selection], active)
			push_rect(
				ctx,
				r.x,
				r.y,
				r.w,
				r.h,
				bg,
				alpha = u8(255 * max(active, hot)),
			)
			if active > 0 do push_rect(ctx, r.x, r.y, 3 * active, r.h, p[.Accent])
		} else {
			separator(
				ctx,
				{
					r.x + gutter,
					r.y + r.h - 1,
					r.w - 2 * gutter,
					1,
				},
				.Divider,
			)
		}
	}
	return state
}

// Emit only the visible items. Matching and filtering belong
// to the data source and never run in the draw loop.
list_box :: proc(
	ctx: ^Context,
	r: headless.Rect,
	list: ^headless.List,
	values: []string,
	font: ^Font = nil,
	stride := 32,
	keys := true,
	multiple: []bool = nil,
	anchor: ^int = nil,
) -> (
	chosen: int,
) {
	chosen = -1
	count := len(values)
	assert(
		stride > 0 &&
		(len(multiple) == 0 || len(multiple) >= count),
	)
	if keys {
		headless.scroll_keys(
			ctx.input,
			list,
			count,
			stride,
			r.h,
		)
		if headless.pressed(ctx.input, .Enter) ||
		   headless.pressed(
			   ctx.input,
			   .Space,
		   ) {chosen = list.selected}
	}
	if chosen < 0 || chosen >= count do chosen = -1
	v := rows(ctx, list, r, count, stride)
	a := v.area
	headless.push_clip(&ctx.frame, a.x, a.y, a.w, a.h)
	defer headless.pop_clip(&ctx.frame)
	p := &ctx.theme.palette
	for i in v.first ..< v.end {
		cell := row_rect(&v, i)
		on :=
			len(multiple) > 0 ? multiple[i] : list.selected == i
		if ctx.reader != nil {
			kind: headless.Role = len(multiple) > 0 ? .Check : .Radio
			headless.describe(
				ctx, kind, values[i], on, key = u64(i)+1,
			)
		}
		state := row(ctx, cell, i, on)
		if state.pressed do chosen = i
		if keys && len(multiple) > 0 && i == list.selected do push_rect(ctx, cell.x, cell.y + 3, 2, cell.h - 6, p[.Accent])
		label(
			ctx,
			headless.inset(cell, 10, 0),
			values[i],
			on ? p[.Accent] : p[.Text],
			font,
		)
	}
	if chosen >= 0 {
		if len(multiple) > 0 do headless.select_range(ctx.input, multiple[:count], chosen, anchor)
		list.selected = chosen
	}
	return
}

Tree_Action :: enum {
	None,
	Select,
	Toggle,
	Check,
}

// Nodes are a flat visible range. Resolve the check target
// before expansion, so one press cannot perform both actions.
tree_row :: proc(
	ctx: ^Context,
	r: headless.Rect,
	index, depth: int,
	selected, branch, expanded: bool,
	checked: ^bool = nil,
	check_space := false,
	indent := f32(22),
	padding := f32(15),
	style: Row_Style = .Striped,
	mixed := false,
	arrow := f32(20),
	title := "",
	key: u64 = 0,
	detail := "",
) -> (
	content: headless.Rect,
	action: Tree_Action,
	over: bool,
) {
	if ctx.reader != nil {
		status := detail
		if branch do status = expanded ? "Expanded" : "Collapsed"
		headless.describe(ctx, .Button, title, selected, status, key = key)
	}
	state := row(ctx, r, index, selected, style, padding)
	over = state.hovered
	x := r.x + padding + f32(depth) * indent
	if branch {
		disclosure(
			ctx,
			x,
			r.y + r.h / 2,
			expanded,
			ctx.theme.palette[.Secondary],
			u64(index),
		)
	}
	x += arrow
	if state.pressed do action = branch ? .Toggle : .Select
	if checked != nil {
		if ctx.reader != nil {
			headless.describe(
				ctx, .Check, title, checked^, detail,
				key = key, mixed = mixed,
			)
		}
		// Keep the hit slop inside this row even in a dense tree.
		// Activation by keyboard or reader needs no pointer press.
		top := r.y + (r.h - 16) * 0.5
		hit := headless.pressable(
			ctx, x-3, max(r.y, top-3),
			min(22, r.x+r.w-x+3), min(22, r.h),
		)
		checkbox_mark(ctx, x, top, 16, checked^, mixed, hit)
		if hit.pressed do action = .Check
	}
	if check_space || checked != nil do x += 28
	content = {x, r.y, max(0, r.x + r.w - x), r.h}
	return
}

// Return the press and an overflow hint for a sortable header.
// The previous line pass already knows the advance and cut.
sort_header :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title: string,
	font: ^Font,
	active, descending: bool,
	dragging := false,
) -> (
	pressed, hint: bool,
) {
	if ctx.reader != nil do headless.describe(ctx, .Button, title, active)
	over, hit := headless.action_rect(
		&ctx.frame,
		r.x - 2,
		r.y,
		r.w - 12,
		r.h,
	)
	p := &ctx.theme.palette
	ink := over || active ? p[.Text] : p[.Secondary]
	limit := max(1, r.w - (active ? 33 : 16))
	y := r.y + r.h / 2 + 6
	width: f32
	cut: bool
	if font == nil {
		width = min(limit, measure_text(ctx.font, title))
		cut = label(ctx, {r.x, r.y, limit, r.h}, title, ink)
	} else {
		width, cut = push_line(
			ctx,
			font,
			r.x,
			y,
			title,
			ink,
			max_w = limit,
		)
	}
	if active {
		at := r.x + width + 11
		sign :=
			2 * reaction(ctx, r.x, y, .Expand, descending) - 1
		push_rect(ctx, at, y - 10, 1.5, 11, p[.Accent])
		stroke(
			ctx,
			at - 4,
			y - 5,
			at,
			y - 5 + sign * 4,
			p[.Accent],
		)
		stroke(
			ctx,
			at + 4,
			y - 5,
			at,
			y - 5 + sign * 4,
			p[.Accent],
		)
	}
	return hit && !dragging, over && cut
}

// Press a column header to sort. Pass a nil order to render
// a fixed header, for example a tree with its own hierarchy.
Sort :: struct {
	column:     int,
	descending: bool,
}

table_header :: proc(
	ctx: ^Context,
	r: headless.Rect,
	cols: ^headless.Columns($C),
	titles: [C]string,
	font: ^Font = nil,
	sort: ^Sort = nil,
	dragging := false,
	inset: f32 = 0,
) -> (
	changed: bool,
) {
	for c in C {
		width := cols.width[c]
		if width <= 0 do continue
		x := cols.x[c]
		if c == C(0) {
			x += inset
			width -= inset
		}
		rect := headless.Rect{x, r.y, width, r.h}
		if sort == nil {
			label(
				ctx,
				rect,
				titles[c],
				ctx.theme.palette[.Secondary],
				font,
			)
			continue
		}
		on := sort.column == int(c)
		hit, _ := sort_header(
			ctx,
			rect,
			titles[c],
			font,
			on,
			sort.descending,
			dragging,
		)
		if hit {
			sort^ = {int(c), on && !sort.descending}
			changed = true
		}
	}
	return
}

// Reserve the artwork aperture before requesting a texture.
// Callers can draw a custom fallback while the tile is loading.
thumbnail :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title, detail: string,
	selected: bool,
	font: ^Font = nil,
	small: ^Font = nil,
	image: Glyph = {},
	two_lines := false,
	detail_inset: f32 = 0,
) -> (
	art: headless.Rect,
	state: headless.Interaction,
) {
	if ctx.reader != nil do headless.describe(ctx, .Button, title, selected, detail)
	state = card(ctx, r, selected)
	p := &ctx.theme.palette
	row := headless.Rect{r.x + 12, r.y + r.h - 54, r.w - 24, 22}
	ink := selected || state.pressed ? p[.Accent] : p[.Text]
	split := two_lines && r.h >= 110 && row.w > 0 && text_width(ctx, title, font) > row.w
	art = {
		r.x + 10,
		r.y + 9,
		max(0, r.w - 20),
		max(0, r.h - (split ? 88 : 69)),
	}
	if image.w > 0 do fit_image(ctx, image, art.x, art.y, art.w, art.h)
	if split {
		block := wrap(ctx, title, row.w, font)
		y := row.y - 3
		paragraph(ctx, row.x, &y, block, ink, 19, 2)
	} else do label(ctx, row, title, ink, font)
	row.y += 23
	row.w -= detail_inset
	label(ctx, row, detail, p[.Secondary], small)
	return
}

Thumbnail :: struct {
	image:         Glyph,
	title, detail: string,
}

thumbnail_grid :: proc(
	ctx: ^Context,
	r: headless.Rect,
	list: ^headless.List,
	tiles: []Thumbnail,
	cols: int,
	stride := 192,
	gap := f32(12),
	font: ^Font = nil,
	small: ^Font = nil,
	keys := true,
) -> (
	picked: int,
) {
	picked = -1
	assert(cols > 0 && stride > 0)
	if keys && len(tiles) > 0 {
		for key in headless.input_keys(ctx.input) {
			at, moved := headless.destination(
				key,
				list.selected,
				len(tiles),
				max(1, int(r.h) / stride),
				cols,
			)
			if moved {
				list.selected = clamp(at, 0, len(tiles) - 1)
				top := list.selected / cols * stride
				list.scroll = clamp(
					list.scroll,
					min(top, top + stride - int(r.h)),
					top,
				)
			}
			if key == .Enter do picked = list.selected
		}
	}
	v := rows(ctx, list, r, len(tiles), stride, cols)
	a := v.area
	headless.push_clip(ctx, a.x, a.y, a.w, a.h)
	defer headless.pop_clip(ctx)
	for i in v.first ..< v.end {
		tile := &tiles[i]
		_, state := thumbnail(
			ctx,
			row_rect(&v, i, gap),
			tile.title,
			tile.detail,
			list.selected == i,
			font,
			small,
			tile.image,
		)
		if state.pressed do picked, list.selected = i, i
	}
	return
}

// The handle strip is separate from the row's interactive content.
// Scroll and offscreen starts use the same visible-row coordinates.
reorder :: proc(
	ctx: ^Context,
	s: ^headless.Reorder,
	handles: headless.Rect,
	top, stride: f32,
	values: []$T,
	first := 0,
) -> bool {
	if headless.reorder(
		ctx,
		s,
		handles,
		top,
		stride,
		len(values),
		first,
	) {
		headless.move_item(values, s.from, s.to)
		ctx.animating = true
		return true
	}
	if s.held {
		y := top + f32(s.to - first) * stride
		if s.to > s.from do y += stride
		y = clamp(
			y,
			handles.y,
			max(handles.y, handles.y + handles.h - 2),
		)
		separator(ctx, {handles.x, y, handles.w, 2}, .Accent)
	}
	return false
}

Row_Action :: enum {
	None,
	Up,
	Down,
	Remove,
}

order_buttons :: proc(
	ctx: ^Context,
	r: headless.Rect,
	index, count: int,
	font: ^Font = nil,
	remove := "×",
	remove_width: f32 = 0,
) -> (
	action, hovered: Row_Action,
) {
	w := remove_width > 0 ? remove_width : (r.w - 4) / 3
	s := headless.strip(r, .Horizontal, 3, 2, w, 2)
	for kind in ([?]Row_Action{.Up, .Down, .Remove}) {
		cell :=
			kind == .Remove ? headless.take(&s, 0, w) : headless.take(&s)
		enabled :=
			kind == .Up ? index > 0 : kind == .Down ? index + 1 < count : true
		title :=
			kind == .Up ? "↑" : kind == .Down ? "↓" : remove
		over: bool
		if button(ctx, cell.x, cell.y, cell.w, cell.h, title, font = font, enabled = enabled, hovered = &over) do action = kind
		if over do hovered = kind
	}
	return
}

// A fixed label column with the remaining width given to the value.
pair :: proc(
	ctx: ^Context,
	r: headless.Rect,
	split: f32,
	title, detail: string,
	font: ^Font = nil,
	small: ^Font = nil,
) -> bool {
	p := &ctx.theme.palette
	name, value := headless.partition(r, .Horizontal, split)
	if value.w > 0 do name.w -= 8
	clipped := label(ctx, name, title, p[.Text], font)
	return(
		label(ctx, value, detail, p[.Secondary], small) ||
		clipped \
	)
}

// Keep the whole row clickable. A locked setting has no check target.
check_row :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title, detail, tail: string,
	split: f32,
	on: bool,
	enabled := true,
	font: ^Font = nil,
	small: ^Font = nil,
	id: u64 = 0,
) -> bool {
	if ctx.reader != nil {
		headless.describe(ctx, .Check, title, on, detail)
	}
	state := row(
		ctx,
		r,
		0,
		false,
		.Raised,
		id = id,
		enabled = enabled,
	)
	if enabled do checkbox_mark(ctx, r.x + 16, r.y + (r.h - 17) * 0.5, 17, on)
	area := headless.Rect{r.x + 52, r.y, r.w - 68, r.h}
	if tail != "" {
		span := min(
			area.w,
			max(32, text_width(ctx, tail, font) + 4),
		)
		value, free := headless.partition(
			area,
			.Horizontal,
			span,
			true,
		)
		label(ctx, value, tail, ctx.theme.palette[.Text], font)
		area = free
		area.w -= 16
	}
	pair(ctx, area, split, title, detail, font, small)
	return state.pressed
}

// Two lines with an optional trailing action area.
summary_row :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title, detail: string,
	actions: f32 = 0,
	font: ^Font = nil,
	small: ^Font = nil,
) -> headless.Rect {
	body := headless.inset(panel(ctx, r), 12, 0)
	controls, text := headless.partition(
		body,
		.Horizontal,
		actions,
		true,
	)
	if actions > 0 do text.w -= 12
	p := &ctx.theme.palette
	shift := min(12.5, text.h * 0.25)
	text.y -= shift
	label(ctx, text, title, p[.Text], font)
	text.y += 2 * shift
	label(ctx, text, detail, p[.Secondary], small)
	return controls
}

// Translate a fixed-height page within its viewport. The returned
// content bounds exclude the scrollbar. Clip its children to r.
scroll_page :: proc(
	ctx: ^Context,
	list: ^headless.List,
	r: headless.Rect,
	total: int,
) -> headless.Rect {
	offset := scroll_area(
		ctx,
		&list.motion,
		&list.scroll,
		r.x,
		r.y,
		r.w,
		r.h,
		total,
	)
	width := r.w
	if f32(total) > r.h do width = max(0, width - SCROLL_W)
	return {r.x, r.y - f32(offset), width, f32(total)}
}

// Ask the model only for the headings visible in the contents rail.
// Return the clicked section so the caller can unfold it before jumping.
section_map :: proc(
	ctx: ^Context,
	r: headless.Rect,
	nav: ^headless.Section_Map,
	list: ^headless.List,
	groups: []headless.Section,
	layout: ^headless.Section_Layout,
	limit: int,
	source: $T,
	$title: proc(
		data: T,
		s: headless.Section,
		width: f32,
	) -> string,
	font: ^Font = nil,
	hint: ^string = nil,
	stride := 30,
) -> int {
	if layout.shown == 0 do return -1
	active := headless.follow_heading(
		ctx,
		nav,
		list,
		groups,
		layout,
		r,
		limit,
		stride,
	)
	view := rows(
		ctx,
		&nav.list,
		r,
		layout.shown,
		stride,
		reserve = true,
	)
	if view.first >= view.end do return -1
	headless.push_clip(ctx, r.x, r.y, r.w, r.h)
	defer headless.pop_clip(ctx)
	p := &ctx.theme.palette
	i := headless.heading_index(groups, view.first + 1)
	for number in view.first ..< view.end {
		s := groups[i]
		on := number + 1 == active
		cell := row_rect(&view, number)
		left := cell.x + 12 + min(70, f32(s.indent) * 13)
		room := cell.x + cell.w - left - 7
		if s.folded do room -= 13
		name := title(source, s, max(1, room))
		if ctx.reader != nil {
			headless.describe(ctx, .Button, name, on, key = u64(i)+1)
		}
		state := row(
			ctx,
			headless.inset(cell, 0, 1),
			number + 1,
			on,
		)
		if on do chevron(ctx, cell.x+2, cell.y + cell.h/2 - 5, p[.Accent])
		if s.folded {
			chevron(
				ctx,
				left,
				cell.y + cell.h * 0.5 - 5,
				on ? p[.Accent] : p[.Secondary],
			)
			left += 13
		}
		tone :=
			on ? p[.Accent] : state.hovered || s.after != 0 ? p[.Text] : p[.Secondary]
		if label(ctx, {left, cell.y, room, cell.h}, name, tone, font) && state.hovered && hint != nil do hint^ = name
		if state.pressed do return i
		if number + 1 == view.end do break
		i = s.folded && s.after != 0 ? s.after : i + 1
		for i < len(groups) && groups[i].hidden do i += 1
	}
	return -1
}

// A filter item may represent a complete branch. A press outside
// the checkbox toggles expansion, or checks a plain item.
check_item :: proc(
	ctx: ^Context,
	r: headless.Rect,
	index: int,
	title: string,
	on: bool,
	font: ^Font = nil,
	mixed := false,
	indent: f32 = 0,
	branch := false,
	expanded := false,
	hint: ^string = nil,
) -> Tree_Action {
	body := r
	action: Tree_Action
	over: bool
	key := u64(index) + 1
	if branch {
		checked := on
		body, action, over = tree_row(
			ctx, r, index, 0, false, true, expanded,
			&checked, padding = 7 + max(0, indent - 16),
			style = .Plain, mixed = mixed, arrow = 16,
			title = title, key = key,
		)
	} else {
		// A leaf has one target covering both mark and label.
		if ctx.reader != nil {
			headless.describe(
				ctx, .Check, title, on, key = key, mixed = mixed,
			)
		}
		state := row(ctx, r, index, false)
		if state.pressed do action = .Check
		over = state.hovered
		x := r.x + 7 + max(0, indent)
		checkbox_mark(ctx, x, r.y + (r.h-16)/2, 16, on, mixed)
		body.x, body.w = x+28, max(0, r.x+r.w-x-28)
	}
	p := &ctx.theme.palette
	ink :=
		on || mixed ? p[.Accent] : over || branch ? p[.Text] : p[.Secondary]
	if label(ctx, body, title, ink, font) && over && hint != nil do hint^ = title
	return action
}
