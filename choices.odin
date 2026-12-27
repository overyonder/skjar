package skjar

import "headless"

// Shared by the command palette, combo box and drop-downs. The
// returned index always belongs to the caller's unfiltered array.
choice_list :: proc(
	ctx: ^Context,
	r: headless.Rect,
	p: ^headless.Picker,
	items: []$T,
	font: ^Font = nil,
	small: ^Font = nil,
	query := "",
	editing := false,
	stride := 36,
	multiple: []bool = nil,
	faces: []^Font = nil,
	revision: u64 = 0,
	accept := false,
	empty := "No matches",
	keys := true,
) -> (
	picked: int,
) {
	assert(len(multiple) == 0 || len(multiple) == len(items))
	assert(len(faces) == 0 || len(faces) == len(items))
	picked = -1
	n := headless.filter_choices(p, items, query, revision)
	if n == 0 {
		label(
			ctx,
			r,
			empty,
			ctx.theme.palette[.Secondary],
			font,
			.Center,
		)
		return
	}
	if keys && headless.choice_keys(ctx.input, &p.list, n, stride, r.h, editing) || accept do picked = headless.choice_index(p, p.list.selected)
	v := rows(ctx, &p.list, r, n, stride)
	headless.push_clip(ctx, r.x, r.y, r.w, r.h)
	defer headless.pop_clip(ctx)
	for i in v.first ..< v.end {
		at := headless.choice_index(p, i)
		title, detail := headless.choice_text(&items[at])
		mark: Menu_Mark =
			len(multiple) == 0 ? .None : multiple[at] ? .Checked : .Box
		face := len(faces) != 0 ? faces[at] : font
		state := menu_item(
			ctx,
			row_rect(&v, i, 2),
			title,
			face,
			i == p.list.selected,
			true,
			mark,
			detail,
			small,
		)
		if state.pressed {
			p.list.selected = i
			picked = at
		}
	}
	if picked >= 0 {
		if len(multiple) > 0 do multiple[picked] = !multiple[picked]
		ctx.animating = true
	}
	return
}

// Pass a parallel slice of pre-baked faces to preview a font in its
// own type. Multiple selection uses caller-owned bits and stays open.
select_box :: proc(
	ctx: ^Context,
	r: headless.Rect,
	p: ^headless.Picker,
	items: []string,
	selected: int,
	font: ^Font = nil,
	hint := "Select…",
	multiple: []bool = nil,
	faces: []^Font = nil,
	id: u64 = 0,
) -> int {
	assert(len(faces) == 0 || len(faces) == len(items))
	has := selected >= 0 && selected < len(items)
	value := has ? items[selected] : hint
	face := has && len(faces) > 0 ? faces[selected] : font
	trigger := select_button(
		ctx,
		r,
		value,
		face,
		id,
		on = p.open,
	)
	if trigger.pressed {
		p.open = !p.open
		p.list = {
			selected = max(0, selected),
			scroll   = max(0, selected - 3) * 36,
		}
	}
	if !p.open do return -1
	bounds := headless.popup_rect(
		ctx,
		r,
		r.w,
		12 + 36 * f32(clamp(len(items), 1, 9)),
	)
	if popover(ctx, bounds) && !trigger.pressed {
		p.open = false
		ctx.animating = true
		return -1
	}
	chosen := choice_list(
		ctx,
		headless.inset(bounds, 6, 6),
		p,
		items,
		font,
		multiple = multiple,
		faces = faces,
		keys = !trigger.pressed,
	)
	if !trigger.pressed && chosen >= 0 && len(multiple) == 0 do p.open = false
	return chosen
}

// An editable combo. Turn off the arrow for inline autocomplete.
// The caller owns the buffer, including free-form values.
combo_box :: proc(
	ctx: ^Context,
	r: headless.Rect,
	p: ^headless.Picker,
	items: []$T,
	buf: []u8,
	used: ^int,
	hint := "",
	font: ^Font = nil,
	arrow := true,
	revision: u64 = 0,
) -> (
	picked: int,
	edit: headless.Edit,
) {
	picked = -1
	toggle := false
	if p.open do edit = headless.edit_input(ctx.input, buf, used, &p.caret)
	state, _ := entry(
		ctx,
		r,
		string(buf[:used^]),
		p.open,
		&p.caret,
		hint,
		font,
		reserve = arrow ? 36 : 0,
		limit = len(buf),
		buffer = raw_data(buf),
	)
	if state.pressed do p.open = true
	if state.pressed || edit.changed do p.browse = false
	if arrow {
		toggle =
			icon_button(ctx, {r.x + r.w - 36, r.y, 36, r.h}, .Down, p.open).pressed
		if toggle do p.open, p.browse = !p.open, true
	}
	if !p.open do return
	value := string(buf[:used^])
	query := p.browse ? "" : value
	bounds := headless.popup_rect(
		ctx,
		r,
		r.w,
		12 + 36 * f32(clamp(len(items), 1, 8)),
	)
	if popover(ctx, bounds) && !toggle && !state.pressed {
		p.open = false
		ctx.animating = true
		return
	}
	picked = choice_list(
		ctx,
		headless.inset(bounds, 6, 6),
		p,
		items,
		font,
		query = query,
		editing = true,
		revision = revision,
		accept = edit.submitted,
	)
	if picked >= 0 {
		title, _ := headless.choice_text(&items[picked])
		if len(title) <= len(buf) {
			edit.changed |= title != value
			used^ = copy(buf, title)
			headless.set_caret(&p.caret, used^)
		} else do edit.full = true
	}
	if picked >= 0 || edit.submitted {
		p.open = false
		ctx.animating = true
	}
	return
}

// Inline variant for a sidebar, dialog or settings page.
command_list :: proc(
	ctx: ^Context,
	r: headless.Rect,
	p: ^headless.Picker,
	items: []$T,
	buf: []u8,
	used: ^int,
	hint := "Search",
	font: ^Font = nil,
	small: ^Font = nil,
	revision: u64 = 0,
	stride := 39,
) -> int {
	top, body := headless.partition(r, .Vertical, 44)
	focus := true
	search(ctx, top, buf, used, &focus, &p.caret, hint, font)
	body.y += 12
	body.h = max(0, body.h - 12)
	return choice_list(
		ctx,
		body,
		p,
		items,
		font,
		small,
		string(buf[:used^]),
		true,
		stride,
		revision = revision,
	)
}

command_palette :: proc(
	ctx: ^Context,
	p: ^headless.Picker,
	items: []$T,
	buf: []u8,
	used: ^int,
	hint := "Find a command…",
	font: ^Font = nil,
	small: ^Font = nil,
	revision: u64 = 0,
) -> int {
	if !p.open do return -1
	body := dialog(
		ctx,
		max(0, min(570, ctx.width - 24)),
		max(0, min(460, ctx.height - 24)),
		14,
	)
	i := ctx.input
	if headless.pressed(i, .Escape) ||
	   i.mouse_pressed &&
		   !headless.contains(
				   headless.inset(body, -14, -14),
				   i.press_x,
				   i.press_y,
			   ) {
		p.open = false
		ctx.animating = true
		return -1
	}
	at := command_list(
		ctx,
		body,
		p,
		items,
		buf,
		used,
		hint,
		font,
		small,
		revision,
	)
	if at >= 0 do p.open = false
	return at
}

// Return the original tag index to remove, or text to append.
// A submitted tag borrows buf until its next edit.
tag_input :: proc(
	ctx: ^Context,
	r: headless.Rect,
	tags: []string,
	buf: []u8,
	used: ^int,
	focus: ^bool,
	c: ^headless.Caret,
	hint := "Add tag",
	font: ^Font = nil,
) -> (
	added: string,
	removed: int,
) {
	removed = -1
	a := headless.flow(r, min(34, r.h), 6, 6)
	p := &ctx.theme.palette
	if focus^ && used^ == 0 && headless.pressed(ctx.input, .Backspace) do removed = len(tags) - 1
	headless.push_clip(ctx, r.x, r.y, r.w, r.h)
	defer headless.pop_clip(ctx)
	for title, i in tags {
		w := min(r.w, text_width(ctx, title, font) + 39)
		if a.y + 2 * a.height + a.gap_y > r.y + r.h && a.x + w + 6 + min(96, r.w) > r.x + r.w do break
		box := headless.place(&a, w)
		panel(ctx, box, .Selection, radius = 6)
		label(
			ctx,
			{box.x + 10, box.y, box.w - 37, box.h},
			title,
			p[.Text],
			font,
		)
		if icon_button(ctx, {box.x + box.w - 29, box.y, 29, box.h}, .Close).pressed do removed = i
	}
	cell := headless.place(&a, min(96, r.w))
	cell.w = max(0, r.x + r.w - cell.x)
	reply := field(ctx, cell, buf, used, focus, c, hint, font)
	if reply.submitted && used^ > 0 {
		added = string(buf[:used^])
		used^, c^, focus^ = 0, {}, true
		ctx.animating = true
	}
	if removed >= 0 do ctx.animating = true
	return
}
