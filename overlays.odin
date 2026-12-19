package skjar

import "core:math"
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
