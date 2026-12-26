package skjar

import "core:strconv"
import "headless"

// The caption can be a formatted value. Report a click in the
// middle separately so a scale can provide a reset action.
stepper :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: string,
	font: ^Font = nil,
	previous := true,
	next := true,
	zoom := false,
) -> (
	step: int,
	reset: bool,
	hover: int,
) {
	p := &ctx.theme.palette
	panel(ctx, r, .Chip, radius = 6, border = 1)
	w := min(r.h + 1, r.w / 3)
	if ctx.reader != nil do headless.describe(ctx, .Button, zoom ? "Zoom out" : "Decrease", value = value)
	left := icon_button(
		ctx,
		{r.x + 1, r.y + 1, w, r.h - 2},
		.Minus,
		enabled = previous,
	)
	if ctx.reader != nil do headless.describe(ctx, .Button, zoom ? "Zoom in" : "Increase", value = value)
	right := icon_button(
		ctx,
		{r.x + r.w - w - 1, r.y + 1, w, r.h - 2},
		.Plus,
		enabled = next,
	)
	mid := headless.inset(r, w + 1, 1)
	if ctx.reader != nil do headless.describe(ctx, .Button, zoom ? "Reset zoom" : "Reset", value = value)
	over, hit := headless.action_rect(
		ctx,
		mid.x,
		mid.y,
		mid.w,
		mid.h,
	)
	highlight(ctx, mid.x, mid.y, mid.w, mid.h, over)
	label(
		ctx,
		mid,
		value,
		over ? p[.Accent] : p[.Text],
		font,
		.Center,
	)
	return int(right.pressed) - int(left.pressed),
		hit,
		left.hovered ? -1 : right.hovered ? 1 : over ? 0 : 2
}

spinbox :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: ^int,
	lo, hi: int,
	step := 1,
	font: ^Font = nil,
) -> bool {
	assert(hi >= lo && step > 0)
	buf: [24]u8 = ---
	digits := strconv.write_int(buf[:], i64(value^), 10)
	delta, _, _ := stepper(
		ctx,
		r,
		digits,
		font,
		value^ > lo,
		value^ < hi,
	)
	if delta == 0 do return false
	value^ = int(
		clamp(
			i128(value^) + i128(step) * i128(delta),
			i128(lo),
			i128(hi),
		),
	)
	return true
}

pagination :: proc(
	ctx: ^Context,
	r: headless.Rect,
	previous, next: int,
	caption: string = "",
	font: ^Font = nil,
	activate: ^bool = nil,
) -> int {
	w := min(r.w / 2, r.h)
	back := icon_button(
		ctx,
		{r.x, r.y, w, r.h},
		.Previous,
		enabled = previous >= 0,
	)
	forward := icon_button(
		ctx,
		{r.x + r.w - w, r.y, w, r.h},
		.Next,
		enabled = next >= 0,
	)
	if activate != nil {
		activate^ = button(
			ctx,
			r.x + w,
			r.y,
			r.w - 2 * w,
			r.h,
			caption,
			quiet = true,
			font = font,
		)
	} else if caption != "" do label(ctx, headless.inset(r, w, 0), caption, ctx.theme.palette[.Secondary], font, .Center)
	return back.pressed ? previous : forward.pressed ? next : -1
}

select_button :: proc(
	ctx: ^Context,
	r: headless.Rect,
	text: string,
	font: ^Font = nil,
	id: u64 = 0,
	quiet := false,
	on := false,
	reserve: f32 = 0,
) -> headless.Interaction {
	if ctx.reader != nil do headless.describe(ctx, .Button, text, on)
	state := headless.pressable(ctx, r.x, r.y, r.w, r.h, id)
	p := &ctx.theme.palette
	over := state.hovered || state.focused
	if quiet {
		highlight(
			ctx,
			r.x,
			r.y,
			r.w,
			r.h,
			over,
			on,
			identity = id,
		)
		label(
			ctx,
			{r.x + 10, r.y, r.w - 40 - reserve, r.h},
			text,
			over ? p[.Text] : p[.Secondary],
			font,
		)
		chevron(
			ctx,
			r.x + r.w - 20,
			r.y + r.h / 2 - 4,
			p[.Secondary],
			true,
		)
		return state
	}
	bg := control_fill(
		ctx,
		r.x,
		r.y,
		p[.Chip],
		over,
		on,
		p[.Hover],
		id,
	)
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		bg,
		5,
		1,
		over ? p[.Secondary] : p[.Border],
	)
	label(
		ctx,
		{r.x + 11, r.y, r.w - 37 - reserve, r.h},
		text,
		p[.Text],
		font,
	)
	icon(
		ctx,
		.Down,
		r.x + r.w - 18,
		r.y + r.h / 2,
		p[.Secondary],
		bg,
	)
	return state
}

// Keep a header's trailing actions out of the disclosure hit area.
section :: proc(
	ctx: ^Context,
	r: headless.Rect,
	expanded: bool,
	padding: f32 = 14,
	exclude: f32 = 0,
	id: u64 = 0,
) -> (
	body: headless.Rect,
	state: headless.Interaction,
) {
	p := &ctx.theme.palette
	state = headless.pressable(
		ctx,
		r.x,
		r.y,
		r.w - exclude,
		r.h,
		id,
	)
	bg := control_fill(
		ctx,
		r.x,
		r.y,
		p[.Panel],
		state.hovered || state.focused,
		false,
		p[.Hover],
		id,
	)
	push_rect(ctx, r.x, r.y, r.w, r.h, bg)
	separator(ctx, {r.x, r.y + r.h - 1, r.w, 1})
	disclosure(
		ctx,
		r.x + padding - 1,
		r.y + r.h / 2,
		expanded,
		p[.Accent],
		id,
	)
	return {
			r.x + padding + 18,
			r.y,
			max(0, r.w - padding - 18 - exclude),
			r.h,
		},
		state
}

// Call in order and draw the open item's body immediately.
// No child measurements or second pass when the selection changes.
accordion :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title: string,
	index: int,
	opened: ^int,
	font: ^Font = nil,
) -> bool {
	if ctx.reader != nil do headless.describe(ctx, .Button, title, opened^ == index)
	body, state := section(ctx, r, opened^ == index)
	label(ctx, body, title, ctx.theme.palette[.Accent], font)
	if state.pressed do opened^ = opened^ == index ? -1 : index
	return opened^ == index
}

breadcrumbs :: proc(
	ctx: ^Context,
	r: headless.Rect,
	parts: []string,
	font: ^Font = nil,
) -> (
	chosen: int,
) {
	p := &ctx.theme.palette
	chosen = -1
	right := r.x + r.w
	for i := len(parts) - 1; i >= 0; i -= 1 {
		w := min(right - r.x, text_width(ctx, parts[i], font))
		if w <= 0 do break
		a := headless.Rect{right - w, r.y, w, r.h}
		if i + 1 == len(parts) {
			label(ctx, a, parts[i], p[.Text], font)
		} else if hyperlink(ctx, a, parts[i], font).pressed {
			chosen = i
		}
		right -= w + 24
		if i > 0 && right >= r.x do icon(ctx, .Next, right + 12, r.y + r.h / 2, p[.Muted], 0)
	}
	return
}

// A fixed header and footer enclose only the active page.
tabs :: proc(
	ctx: ^Context,
	r: headless.Rect,
	titles: []string,
	page: ^int,
	font: ^Font = nil,
	strong: ^Font = nil,
	height := f32(42),
) -> (
	body: headless.Rect,
	changed: bool,
) {
	head := r
	head.h = min(r.h, height)
	i, _ := button_group(
		ctx,
		head,
		titles,
		page^,
		.Tabs,
		font,
		strong,
	)
	if i >= 0 && i != page^ do page^, changed = i, true
	body = {r.x, r.y + head.h, r.w, r.h - head.h}
	return
}

wizard :: proc(
	ctx: ^Context,
	r: headless.Rect,
	steps: []string,
	page: ^int,
	allowed: bool,
	font: ^Font = nil,
) -> (
	body: headless.Rect,
	finished: bool,
) {
	assert(page^ >= 0 && page^ < len(steps))
	p := &ctx.theme.palette
	y := r.y + r.h - 40
	label(
		ctx,
		{r.x, r.y, r.w, 38},
		steps[page^],
		p[.Text],
		font,
	)
	progress_bar(
		ctx,
		r.x,
		r.y + 38,
		r.w,
		3,
		f32(page^ + 1) / f32(len(steps)),
	)
	last := page^ + 1 == len(steps)
	w := min(108, r.w / 2)
	if button(ctx, r.x, y, w, 36, "Back", font = font, enabled = page^ > 0) do page^ -= 1
	if button(
		ctx,
		r.x + r.w - w,
		y,
		w,
		36,
		last ? "Finish" : "Next",
		primary = true,
		font = font,
		enabled = allowed,
	) {
		if last do finished = true
		else do page^ += 1
	}
	return {r.x, r.y + 49, r.w, max(0, r.h - 97)}, finished
}
