package headless

import "core:math"

// Offsets are relative to the responsive default. Resolve each edge in
// header order with enough room for all columns to its right. Measurements
// come only from the header, never from the number or content of rows.
Column_Drag :: struct {
	id:     int,
	grab:   f32,
	active: bool,
}

column_edge :: proc(
	ctx: ^Frame,
	d: ^Column_Drag,
	id: int,
	offset: ^i16,
	default_x, low, high, y: f32,
	grip := f32(12),
	height := f32(40),
	inset := f32(2),
) -> (
	x: f32,
	over, changed, active: bool,
) {
	hi := max(low, high)
	x = clamp(default_x + f32(offset^), low, hi)
	inp := ctx.input
	hit: bool
	over, hit = hit_rect(ctx, x - inset - grip, y, grip, height)
	active = d.active && d.id == id
	if hit && !d.active {
		if inp.press_ctrl {
			changed = offset^ != 0
			offset^ = 0
			x = clamp(default_x, low, hi)
		} else {
			d^ = {id, inp.press_x - x, true}
			active = true
		}
	}
	if active {
		cursor :=
			inp.mouse_released ? inp.release_x : inp.mouse_x
		x = clamp(math.round(cursor - d.grab), low, hi)
		if inp.mouse_released || !inp.mouse_down {
			value := i16(clamp(x - default_x, -32000, 32000))
			changed = value != offset^
			offset^ = value
			d^ = {}
		}
	}
	if active || (over && !d.active) do set_cursor(ctx, .Resize_EW)
	return
}
