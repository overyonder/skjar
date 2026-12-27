package skjar

import "headless"

// Custom, lazy data sources can share the same cells as table.
// Return whether a clipped value should be exposed on hover.
table_cell :: proc(
	ctx: ^Context,
	cols: ^headless.Columns($C),
	col: C,
	r: headless.Rect,
	value: string,
	ink: u32,
	font: ^Font = nil,
	inset: f32 = 0,
	gap: f32 = 16,
) -> bool {
	x, w := cols.x[col] + inset, cols.width[col] - inset - gap
	if w <= 0 || !label(ctx, {x, r.y, w, r.h}, value, ink, font) do return false
	over, _ := headless.hit_rect(ctx, x, r.y, w, r.h)
	return over
}

// Pass an editor for an editable grid. Click to select, Enter to edit,
// Enter or Tab to commit, Escape to discard. Sorting and storage belong
// to the caller. Only the visible slice of the model is read on redraw.
table :: proc(
	ctx: ^Context,
	r: headless.Rect,
	list: ^headless.List,
	cols: ^headless.Columns($C),
	values: [][C]string,
	titles: ^[C]string = nil,
	order: ^Sort = nil,
	editor: ^headless.Cell_Editor = nil,
	font: ^Font = nil,
	stride := 32,
	dragging := false,
	keys := true,
) -> (
	change: headless.Cell_Edit,
	sorted: bool,
) {
	body := r
	if titles != nil {
		header: headless.Rect
		header, body = headless.partition(r, .Vertical, 40)
		sorted = table_header(
			ctx,
			header,
			cols,
			titles^,
			font,
			order,
			dragging,
			8,
		)
	}
	if body.h <= 0 do return
	if editor != nil {
		if editor.row != list.selected || list.selected < 0 || list.selected >= len(values) || editor.column < 0 || editor.column >= len(C) || cols.width[C(editor.column)] <= 0 do editor.editing = false
		if keys do change = headless.grid_keys(ctx.input, list, cols, values, editor, stride, body.h)
	} else if keys do headless.scroll_keys(ctx.input, list, len(values), stride, body.h)
	view := rows(ctx, list, body, len(values), stride)
	area := view.area
	headless.push_clip(ctx, area.x, area.y, area.w, area.h)
	defer headless.pop_clip(ctx)
	if editor != nil && ctx.input.mouse_pressed {
		_, inside := headless.hit_rect(
			ctx,
			area.x,
			area.y,
			area.w,
			area.h,
		)
		editor.focused = inside
		if editor.editing &&
		   editor.column >= 0 &&
		   editor.column < len(C) {
			col := C(editor.column)
			y :=
				view.top +
				f32(list.selected - view.first) * view.stride
			_, same := headless.hit_rect(
				ctx,
				cols.x[col],
				y,
				cols.width[col],
				view.stride,
			)
			if !same do change = headless.finish_cell(editor, list.selected, values[list.selected][col])
		}
	}
	ctx.animating |= change.changed || sorted
	p := &ctx.theme.palette
	for i in view.first ..< view.end {
		item := row_rect(&view, i)
		state := row(ctx, item, i, list.selected == i, .Striped)
		if state.pressed do list.selected = i
		for c in C {
			w := cols.width[c]
			if w <= 0 do continue
			left := cols.x[c]
			if editor != nil && list.selected == i {
				if state.pressed && ctx.input.press_x >= left && ctx.input.press_x < left + w do editor.column = int(c)
				if editor.column == int(c) && editor.focused {
					if editor.editing {
						entry(
							ctx,
							{left, item.y, w, item.h},
							string(editor.draft[:editor.used]),
							true,
							&editor.caret,
							font = font,
							limit = len(editor.draft),
							buffer = raw_data(editor.draft),
						)
						continue
					}
					push_rect(
						ctx,
						left,
						item.y + item.h - 2,
						w,
						2,
						p[.Accent],
					)
				}
			}
			value := values[i][c]
			if change.changed && change.row == i && change.column == int(c) do value = change.value
			first := c == C(0)
			table_cell(
				ctx,
				cols,
				c,
				item,
				value,
				first ? p[.Text] : p[.Secondary],
				font,
				first ? 8 : 0,
			)
		}
	}
	return
}
