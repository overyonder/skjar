package skjar

import "base:intrinsics"
import "headless"
import "platform"

// A program that draws its own bar opens its window with own_frame. In each frame
// it calls window_bar before drawing the bar, and window_button or window_buttons
// after everything else, so that a dialog or a menu can't cover them.

WINDOW_BUTTON :: [2]f32{44, 34}

// The top of the window, down to this height, moves the window wherever nothing in
// it answers the pointer.
window_bar :: proc(ctx: ^Context, height: f32) {
	ctx.bar, ctx.window_buttons = height, {}
}

// Room to leave in the bar: at the left for the system's own buttons, and at the
// right for the ones that window_buttons draws.
window_room :: proc(ctx: ^Context, win: ^platform.Window) -> (left, right: f32) {
	if !platform.frame_visible(win) do return
	return win.frame.inset / ctx.zoom.scale, f32(intrinsics.count_ones(transmute(u8)win.frame.offered)) * WINDOW_BUTTON.x
}

// What the pointer and the keyboard are doing to one of the window's own buttons
Window_Button_State :: struct {
	hovered, held, focused: bool,
}

// One of the window's own buttons, wherever the program puts it. The program draws
// it from what comes back. It acts once the pointer lets go of it. Leave out the
// ones that aren't in win.frame.offered, because this desktop can't do them.
window_button :: proc(ctx: ^Context, win: ^platform.Window, button: platform.Window_Button, r: headless.Rect) -> (state: Window_Button_State) {
	if !platform.frame_visible(win) || button not_in win.frame.offered do return
	input := ctx.input
	ctx.window_buttons[button] = r
	id := u64(0x57_494e_444f_5700) + u64(button) + 1
	control := headless.pressable(ctx, r.x, r.y, r.w, r.h, id)
	acts := ctx.activated == id
	if control.pressed && !acts {
		// The keyboard's focus stays off a button that the pointer has pressed.
		ctx.window_press, ctx.focus, control.focused = id, 0, false
	}
	state = {control.hovered, ctx.window_press == id, control.focused}
	if state.held && input.mouse_released {
		acts = input.release_x >= r.x && input.release_x < r.x + r.w && input.release_y >= r.y && input.release_y < r.y + r.h
	}
	if state.held && !input.mouse_down do ctx.window_press = 0
	if !acts do return
	switch button {
	case .Minimize: platform.minimize(win)
	case .Maximize: platform.set_maximized(win, !win.frame.maximized)
	case .Close:    platform.request_close(win)
	}
	return
}

// Plain ones, in the top right corner
window_buttons :: proc(ctx: ^Context, win: ^platform.Window) {
	_, room := window_room(ctx, win)
	p := &ctx.theme.palette
	x := ctx.width - room
	for button in platform.Window_Button {
		if button not_in win.frame.offered do continue
		r := headless.Rect{x, 0, WINDOW_BUTTON.x, WINDOW_BUTTON.y}
		x += r.w
		state := window_button(ctx, win, button, r)
		if room == 0 do continue
		hot := state.hovered || state.focused
		ink := hot ? p[.Text] : win.focused ? p[.Secondary] : p[.Muted]
		fill := p[.Hover]
		if button == .Close && hot do ink, fill = p[.On_Accent], p[.Accent]
		if hot do push_rect(ctx, r.x, r.y, r.w, r.h, state.held && state.hovered && button != .Close ? p[.Selection] : fill)
		if state.focused && !state.hovered do push_rect(ctx, r.x + 2, r.y + 2, r.w - 4, r.h - 4, fill, 4, 1.5, ink)
		window_mark(ctx, button, win.frame.maximized, r.x + r.w / 2, r.y + r.h / 2, ink)
	}
}

// The marks have the weight of the other icons, on whole pixels so that they stay
// sharp. What lies behind them shows through.
window_mark :: proc(ctx: ^Context, button: platform.Window_Button, maximized: bool, x, y: f32, ink: u32) {
	unit := ctx.pixel.x
	snap :: proc(v, unit: f32) -> f32 {return f32(int(v / unit + 0.5)) * unit}
	line := max(unit, snap(1.5, unit))
	size := snap(11, unit)
	left, top := snap(x - 5.5, unit), snap(y - 5.5, unit)
	switch button {
	case .Minimize:
		push_rect(ctx, left, snap(y - line / 2, unit), size, line, ink)
	case .Maximize:
		shift := maximized ? snap(3, unit) : 0
		if maximized {
			push_rect(ctx, left + shift, top, size - shift, line, ink)
			push_rect(ctx, left + size - line, top + line, line, size - shift - line, ink)
		}
		side := size - shift
		push_rect(ctx, left, top + shift, side, line, ink)
		push_rect(ctx, left, top + size - line, side, line, ink)
		push_rect(ctx, left, top + shift + line, line, side - 2 * line, ink)
		push_rect(ctx, left + side - line, top + shift + line, line, side - 2 * line, ink)
	case .Close:
		icon(ctx, .Close, x, y, ink, 0)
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
