package skjar

import "core:time"
import "headless"

// Keep the timer, never a pointer to a temporary label. A single
// timed wake is enough when the pointer rests over a stationary UI.
Hover :: struct {
	at:    [2]f32,
	since: time.Tick,
	shown: bool,
}

HOVER_DELAY :: 360 * time.Millisecond

hover_wait :: proc(v: ^Hover) -> i32 {
	if v.since == {} || v.shown do return -1
	left := HOVER_DELAY - time.tick_since(v.since)
	return left <= 0 ? 0 : 1 + i32(left / time.Millisecond)
}

tooltip_bounds :: proc(
	ctx: ^Context,
	font: ^Font,
	mx, my: f32,
	message: string,
) -> (
	headless.Rect,
	Paragraph,
) {
	w := min(
		356,
		ctx.width - 20,
		measure_line(font, message) + 28,
	)
	block := wrap(ctx, font, message, w - 26)
	h := f32(16 + 18 * block.count)
	x := clamp(mx + 13, 10, ctx.width - w - 10)
	y := my - h - 12
	if y < 8 do y = my + 20
	return headless.Rect{x, y, w, min(h, ctx.height - y - 8)},
		block
}

tooltip :: proc(
	ctx: ^Context,
	v: ^Hover,
	font: ^Font,
	message: string,
	immediate := false,
) {
	i := ctx.input
	if i == nil ||
	   message == "" ||
	   !i.mouse_inside ||
	   i.mouse_down ||
	   i.mouse_pressed ||
	   i.scroll_y != 0 ||
	   i.key_pressed ||
	   i.key_count != 0 ||
	   ctx.width < 180 ||
	   ctx.height < 100 {
		v^ = {}
		return
	}
	if v.since == {} ||
	   (abs(i.mouse_x - v.at.x) > 4 ||
			   abs(i.mouse_y - v.at.y) > 4) {
		v^ = {
			at    = {i.mouse_x, i.mouse_y},
			since = ctx.now,
		}
	}
	if !immediate && !v.shown && hover_wait(v) != 0 do return
	v.shown = true
	b, block := tooltip_bounds(
		ctx,
		font,
		i.mouse_x,
		i.mouse_y,
		message,
	)
	if b.h < 32 do return
	p := &ctx.theme.palette
	push_rect(
		ctx,
		b.x - 1,
		b.y + 3,
		b.w + 2,
		b.h + 1,
		0,
		7,
		alpha = 44,
	)
	push_rect(
		ctx,
		b.x,
		b.y,
		b.w,
		b.h,
		p[.Panel],
		7,
		1,
		p[.Outline],
	)
	y := b.y + 22
	for line, index in ctx.lines[block.first:][:block.count] {
		last := y + 24 > b.y + b.h
		if last && index + 1 < block.count {
			// Leave space for a final ellipsis even on a soft wrap.
			ellipsis := letter_of(font, '…').advance
			push_line(
				ctx,
				font,
				b.x + 13,
				y,
				line,
				p[.Text],
				max_w = b.w - 26 - ellipsis,
			)
			if measure_line(font, line) <= b.w - 26 - ellipsis {
				push_line(
					ctx,
					font,
					b.x + 13 + measure_line(font, line),
					y,
					"…",
					p[.Text],
				)
			}
		} else {
			push_line(ctx, font, b.x + 13, y, line, p[.Text])
		}
		if last do break
		y += 18
	}
}
