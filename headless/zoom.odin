package headless

// The physical buffer, glyph advances and row metrics stay fixed. One
// inverse transform covers layout, the pointer and clip coordinates.
ZOOM_STOPS := [?]int {
	70,
	80,
	90,
	100,
	110,
	125,
	140,
	150,
	175,
	200,
}

Zoom :: struct {
	percent: int,
	scale:   f32,
	carry:   f32,
}

step_zoom :: proc(ctx: ^Frame, steps: int) {
	z := &ctx.zoom
	if z.percent == 0 do z.percent = 100
	if steps == 0 {
		z.percent = 100
		return
	}
	for stop, i in ZOOM_STOPS {
		if stop == z.percent {
			z.percent =
				ZOOM_STOPS[clamp(i + steps, 0, len(ZOOM_STOPS) - 1)]
			break
		}
	}
}

update_zoom :: proc(
	ctx: ^Frame,
	input: ^Input,
	wheel := true,
) -> bool {
	z := &ctx.zoom
	if z.percent == 0 do z.percent = 100
	if input.zoom_reset do step_zoom(ctx, 0)
	steps := input.zoom_steps
	input.zoom_reset, input.zoom_steps = false, 0
	if input.ctrl_down && wheel && input.scroll_y != 0 {
		if input.direct_scroll {
			z.carry -= input.scroll_y / 48
			steps += int(z.carry)
			z.carry -= f32(int(z.carry))
		} else {
			steps += input.scroll_y > 0 ? -1 : 1
		}
		input.scroll_y = 0
	} else if !input.ctrl_down {
		z.carry = 0
	}
	if steps != 0 do step_zoom(ctx, steps)
	scale := f32(z.percent) / 100
	if scale == z.scale do return false
	z.scale = scale
	return true
}
