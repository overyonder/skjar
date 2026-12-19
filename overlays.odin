package skjar

import "core:math"
import "core:time"
import "headless"

// Give a tour its own density before wrapping. Reserve room
// for the heading, actions and up to four ordinary lines.
tour_card :: proc(
	ctx: ^Context,
	target: headless.Rect,
	body: string,
	font: ^Font = nil,
	small: ^Font = nil,
) -> (
	card, area: headless.Rect,
	compact: bool,
	copy_block: Paragraph,
) {
	W, H := ctx.width, ctx.height
	area = target
	side := max(area.x, W - area.x - area.w)
	room := max(area.y, H - area.y - area.h)
	w := max(1, min(428, W - 32))
	h, gap, pad, leading := f32(148), f32(16), f32(22), f32(22)
	compact =
		side < w + 2 * gap &&
			room < h + 4 * leading + 2 * gap ||
		H < h + 4 * leading + 2 * gap
	if compact {
		w = max(1, min(500, W - 16))
		h, gap, pad, leading = 90, 8, 18, 18
	}
	copy_block = wrap(
		ctx,
		body,
		max(1, w - 2 * pad),
		compact ? small : font,
	)
	h += leading * f32(copy_block.count)
	x, y := (W - w) / 2, (H - h) / 2
	if area.w > 0 {
		x, y =
			area.x + (area.w - w) / 2, area.y + (area.h - h) / 2
		if side >= w + 2 * gap &&
		   (area.h > 124 || room < h + 2 * gap) {
			x =
				area.x >= w + 2 * gap ? area.x - w - gap : area.x + area.w + gap
		} else if area.y + area.h + h + 2 * gap <= H {
			y = area.y + area.h + gap
		} else if area.y >= h + 2 * gap {
			y = area.y - h - gap
		} else {
			// When a target spans the middle of the window, reveal
			// as much of it as possible. Lose gutter before target.
			keep := min(16, area.h)
			bottom := area.y + area.h
			if area.y + area.h / 2 < H / 2 {
				y = H - h - gap
				area.h = clamp(
					y - area.y - gap,
					min(keep, max(0, y - area.y)),
					area.h,
				)
			} else {
				y = gap
				top := max(
					area.y,
					y + h,
					min(bottom - keep, y + h + gap),
				)
				area.h = max(0, bottom - top)
				area.y = top
			}
		}
	}
	card = {
		math.round(clamp(x, gap, max(gap, W - w - gap))),
		math.round(clamp(y, gap, max(gap, H - h - gap))),
		w,
		h,
	}
	return
}

// Four non-overlapping bands leave the target unobscured.
spotlight :: proc(
	ctx: ^Context,
	t: headless.Rect,
	dim := u8(161),
) {
	w, h := ctx.width, ctx.height
	if t.w <= 0 || t.h <= 0 {
		push_rect(ctx, 0, 0, w, h, 0, alpha = dim)
		return
	}
	l, r, top, b := t.x, t.x + t.w, t.y, t.y + t.h
	push_rect(ctx, 0, 0, w, top, 0, alpha = dim)
	push_rect(ctx, 0, b, w, h - b, 0, alpha = dim)
	push_rect(ctx, 0, top, l, b - top, 0, alpha = dim)
	push_rect(ctx, r, top, w - r, b - top, 0, alpha = dim)
	ink := ctx.theme.palette[.Accent]
	push_rect(ctx, l, top, r - l, 2, ink)
	push_rect(ctx, l, b - 2, r - l, 2, ink)
	push_rect(ctx, l, top, 2, b - top, ink)
	push_rect(ctx, r - 2, top, 2, b - top, ink)
}

// Call after restoring input to the foreground. The same surface
// works for menus, custom pickers and other non-modal contents.
popover :: proc(
	ctx: ^Context,
	r: headless.Rect,
) -> (
	dismiss: bool,
) {
	p := &ctx.theme.palette
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		p[.Panel],
		8,
		1,
		p[.Outline],
	)
	i := ctx.input
	return(
		headless.pressed(i, .Escape) ||
		i.mouse_pressed &&
			!headless.contains(r, i.press_x, i.press_y) ||
		i.context_pressed &&
			!headless.contains(r, i.context_x, i.context_y) \
	)
}

backdrop :: proc(ctx: ^Context, opacity: u8 = 182) {
	push_rect(
		ctx,
		0,
		0,
		ctx.width,
		ctx.height,
		0,
		alpha = opacity,
	)
}

dialog :: proc(
	ctx: ^Context,
	width, height: f32,
	padding: f32 = 0,
	opacity: u8 = 182,
) -> headless.Rect {
	if opacity != 0 do backdrop(ctx, opacity)
	r := headless.centered(
		{0, 0, ctx.width, ctx.height},
		width,
		height,
	)
	return panel(
		ctx,
		r,
		padding = padding,
		radius = 9,
		border = 1,
	)
}

Decision :: enum {
	Pending,
	Accept,
	Cancel,
}

// Omit the cancel label for a single-action message box.
message_box :: proc(
	ctx: ^Context,
	title, message: string,
	accept := "OK",
	cancel := "",
	font: ^Font = nil,
	heading: ^Font = nil,
) -> Decision {
	p := &ctx.theme.palette
	w := max(0, min(456, ctx.width - 32))
	lines := wrap(ctx, message, max(1, w - 48), font)
	h := max(
		0,
		min(ctx.height - 32, 144 + 22 * f32(lines.count)),
	)
	body := dialog(ctx, w, h, 24)
	label(
		ctx,
		{body.x, body.y, body.w, 27},
		title,
		p[.Text],
		heading != nil ? heading : font,
	)
	y := body.y + 55
	paragraph(
		ctx,
		body.x,
		&y,
		lines,
		p[.Secondary],
		22,
		max(0, int(body.h - 82) / 22),
	)
	foot := body.y + body.h - 40
	bw := min(170, (body.w - 14) / 2)
	if cancel != "" && button(ctx, body.x, foot, bw, 40, cancel, font = font) || headless.pressed(ctx.input, .Escape) do return .Cancel
	if button(ctx, body.x + body.w - bw, foot, bw, 40, accept, true, font = font) || headless.pressed(ctx.input, .Enter) do return .Accept
	return .Pending
}

// An empty message leaves the returned body for a custom alert.
alert :: proc(
	ctx: ^Context,
	r: headless.Rect,
	message := "",
	font: ^Font = nil,
	tone: Tag = .Accent,
	dismissible := true,
) -> (
	body: headless.Rect,
	dismiss: bool,
) {
	p := &ctx.theme.palette
	push_rect(ctx, r.x, r.y, r.w, r.h, p[.Panel], 9, 1, p[tone])
	body = headless.inset(r, 16, 4)
	if dismissible {
		size := max(0, min(36, r.h - 8))
		dismiss =
			icon_button(ctx, {r.x + r.w - size - 6, r.y + 4, size, size}, .Close).pressed
		body.w = max(0, body.w - size)
	}
	if message != "" do label(ctx, body, message, p[.Text], font)
	return
}

// Return milliseconds until the next wake, or -1 once dismissed.
// An idle notification never asks the renderer to spin.
toast :: proc(
	ctx: ^Context,
	r: headless.Rect,
	since: ^time.Tick,
	message: string,
	font: ^Font = nil,
	duration := 4 * time.Second,
	tone: Tag = .Accent,
) -> i32 {
	if since^ == {} do return -1
	left := duration - time.tick_diff(since^, ctx.now)
	if left > 0 {
		_, dismiss := alert(ctx, r, message, font, tone)
		if !dismiss do return 1 + i32(left / time.Millisecond)
	}
	since^ = {}
	return -1
}
