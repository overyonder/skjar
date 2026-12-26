package headless

// Keep the live input with the caller until the foreground draws.
// Shields can nest. A region shields the pointer alone, so a toast
// need not steal keyboard focus from an editor underneath it.
Shield :: struct {
	live:             ^Input,
	under:            Input,
	focus, activated: u64,
	tabs:             int,
	modal:            bool,
	directions, traversal: ^Directions,
	reader:           ^Reader,
}

contains :: #force_inline proc(r: Rect, x, y: f32) -> bool {
	return(
		x >= r.x &&
		y >= r.y &&
		x < r.x + r.w &&
		y < r.y + r.h \
	)
}

block_input :: proc(
	ctx: ^Frame,
	s: ^Shield,
	region: ^Rect = nil,
) -> (
	outside: bool,
) {
	i := ctx.input
	s.live, s.modal = i, region == nil
	if region == nil {
		s.under = {}
		s.directions, ctx.directions = ctx.directions, nil
		s.reader, ctx.reader = ctx.reader, nil
		s.traversal, ctx.traversal = ctx.traversal, nil
		s.focus, s.activated, s.tabs =
			ctx.focus, ctx.activated, len(ctx.tab_order)
		ctx.focus, ctx.activated = 0, 0
	} else {
		r := region^
		s.under = i^
		if contains(r, i.mouse_x, i.mouse_y) {
			s.under.mouse_inside, s.under.mouse_down =
				false, false
			s.under.scroll_x, s.under.scroll_y = 0, 0
		}
		if contains(r, i.press_x, i.press_y) {
			s.under.mouse_pressed, s.under.mouse_down =
				false, false
		}
		if contains(r, i.release_x, i.release_y) do s.under.mouse_released = false
		if contains(r, i.context_x, i.context_y) do s.under.context_pressed = false
		outside = s.under.mouse_pressed
	}
	ctx.input = &s.under
	return
}

restore_input :: proc(ctx: ^Frame, s: ^Shield) {
	assert(ctx.input == &s.under)
	ctx.input = s.live
	if s.modal {
		ctx.directions, ctx.reader = s.directions, s.reader
		if ctx.reader != nil do ctx.reader.build.layer += 1
		ctx.traversal = s.traversal
		ctx.focus, ctx.activated = s.focus, s.activated
		if len(ctx.tab_order) != s.tabs do resize(&ctx.tab_order, s.tabs)
	}
}

// Position below a trigger or alongside a parent menu item.
// Flip toward available space, then fit to the viewport.
popup_rect :: proc(
	ctx: ^Frame,
	anchor: Rect,
	width, height: f32,
	side := false,
	gap: f32 = 4,
) -> Rect {
	w := clamp(width, 0, max(0, ctx.width - 2 * gap))
	h := clamp(height, 0, max(0, ctx.height - 2 * gap))
	x, y := anchor.x, anchor.y
	if side {
		x += anchor.w + gap
		if x + w > ctx.width - gap do x = anchor.x - w - gap
	} else {
		above := max(0, y - 2 * gap)
		below := max(0, ctx.height - y - anchor.h - 2 * gap)
		h = min(h, max(above, below))
		y += h > below ? -h - gap : anchor.h + gap
	}
	return {
		clamp(x, gap, max(gap, ctx.width - w - gap)),
		clamp(y, gap, max(gap, ctx.height - h - gap)),
		w,
		h,
	}
}
