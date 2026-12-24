package skjar

import "base:intrinsics"
import "headless"
import "platform"

// A program that draws its own bar opens its window with own_frame. In each frame
// it calls window_bar before drawing the bar, and window_buttons after everything
// else, so that a dialog or a menu can't cover them.

WINDOW_BUTTON :: [2]f32{44, 34}

// The top of the window, down to this height, moves the window wherever nothing in
// it answers the pointer.
window_bar :: proc(ctx: ^Context, height: f32) {
	ctx.bar = height
}

// Room to leave in the bar: at the left for the system's own buttons, and at the
// right for the ones that window_buttons draws.
window_room :: proc(ctx: ^Context, win: ^platform.Window) -> (left, right: f32) {
	if !platform.frame_visible(win) do return
	return win.frame.inset / ctx.zoom.scale, f32(intrinsics.count_ones(transmute(u8)win.frame.offered)) * WINDOW_BUTTON.x
}

// Draw what this desktop can do of minimise, maximise and close in the top right
// corner. A button acts once the pointer lets go of it. The one under the pointer
// comes back, for a hint in the program's own words.
window_buttons :: proc(ctx: ^Context, win: ^platform.Window) -> (over: platform.Window_Button, hovered: bool) {
	ctx.window_buttons = {}
	_, room := window_room(ctx, win)
	if room == 0 do return
	p, input := &ctx.theme.palette, ctx.input
	x := ctx.width - room
	for button in platform.Window_Button {
		if button not_in win.frame.offered do continue
		r := headless.Rect{x, 0, WINDOW_BUTTON.x, WINDOW_BUTTON.y}
		x += r.w
		ctx.window_buttons[button] = r
		id := u64(0x57_494e_444f_5700) + u64(button) + 1
		state := headless.pressable(ctx, r.x, r.y, r.w, r.h, id)
		acts := ctx.activated == id
		if state.pressed && !acts {
			// The keyboard's focus stays off a button that the pointer has pressed.
			ctx.window_press, ctx.focus, state.focused = id, 0, false
		}
		held := ctx.window_press == id
		if held && input.mouse_released {
			ctx.window_press = 0
			acts = input.release_x >= r.x && input.release_x < r.x + r.w && input.release_y >= r.y && input.release_y < r.y + r.h
		}
		hot := state.hovered || state.focused
		if state.hovered do over, hovered = button, true
		ink := hot ? p[.Text] : win.focused ? p[.Secondary] : p[.Muted]
		fill := p[.Hover]
		if button == .Close && hot do ink, fill = p[.On_Accent], p[.Accent]
		if hot do push_rect(ctx, r.x, r.y, r.w, r.h, held && state.hovered && button != .Close ? p[.Selection] : fill)
		if state.focused && !state.hovered do push_rect(ctx, r.x + 2, r.y + 2, r.w - 4, r.h - 4, fill, 4, 1.5, ink)
		window_mark(ctx, button, win.frame.maximized, r.x + r.w / 2, r.y + r.h / 2, ink, hot ? fill : p[.Canvas])
		if !acts do continue
		switch button {
		case .Minimize: platform.minimize(win)
		case .Maximize: platform.set_maximized(win, !win.frame.maximized)
		case .Close:    platform.request_close(win)
		}
	}
	if !input.mouse_down do ctx.window_press = 0
	return
}

// Lines as thin as the text's own, on whole pixels so that they stay sharp.
@(private = "file")
window_mark :: proc(ctx: ^Context, button: platform.Window_Button, maximized: bool, x, y: f32, ink, fill: u32) {
	unit := ctx.pixel.x
	snap :: proc(v, unit: f32) -> f32 {return f32(int(v / unit + 0.5)) * unit}
	line := max(1, f32(int(1.2 / unit + 0.5))) * unit
	size := snap(10, unit)
	left, top := snap(x - 5, unit), snap(y - 5, unit)
	switch button {
	case .Minimize:
		push_rect(ctx, left, snap(y, unit), size, line, ink)
	case .Maximize:
		if !maximized {
			push_rect(ctx, left, top, size, size, fill, 1, line, ink)
			return
		}
		small, shift := snap(8, unit), snap(2, unit)
		push_rect(ctx, left + shift, top, small, small, fill, 1, line, ink)
		push_rect(ctx, left, top + shift, small, small, fill, 1, line, ink)
	case .Close:
		stroke(ctx, x - 4.7, y - 4.7, x + 4.7, y + 4.7, ink, 1.4)
		stroke(ctx, x + 4.7, y - 4.7, x - 4.7, y + 4.7, ink, 1.4)
	}
}

// The system asks about the bar between frames, in the window's own units.
@(private)
publish_bar :: proc(ctx: ^Context, win: ^platform.Window) {
	if !win.frame.on do return
	z := ctx.zoom.scale
	if z != 1 do for &r in ctx.bar_controls do r = {r.x * z, r.y * z, r.w * z, r.h * z}
	buttons := ctx.window_buttons
	for &r in buttons do r = {r.x * z, r.y * z, r.w * z, r.h * z}
	platform.set_bar(win, ctx.bar * z, buttons, ctx.bar_controls[:])
}
