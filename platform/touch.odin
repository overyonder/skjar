#+private
package platform

import "core:time"

// A button acts on the press. Wait for the finger to lift before
// giving it a tap, or a swipe would open the row it started on.
Contact :: struct {
	id:         u32,
	active:     bool,
	started:    time.Tick,
	start, at:  [2]f32,
	draggable:  bool,
	motion:     enum {Still, Drag, Across, Along},
}

begin_touch :: proc(win: ^Window, id: u32, at: [2]f32) {
	i := win.input
	if i == nil || i.mouse_down || win.touch.active do return
	win.touch = {id = id, active = true, started = time.tick_now(), start = at, at = at}
	i.mouse_x, i.mouse_y, i.mouse_inside = at.x, at.y, true
	// The slider or scrollbar under the finger can claim the drag
	// during layout, including in a scaled copy of the input.
	i.touch_drag = &win.touch.draggable
	motion_event(win)
}

move_touch :: proc(win: ^Window, id: u32, at: [2]f32) {
	t, i := &win.touch, win.input
	if !t.active || t.id != id || i == nil do return
	delta := t.at - at
	if t.motion == .Still {
		if max(abs(delta.x), abs(delta.y)) < 8 do return
		i.touch_drag = nil
		if t.draggable {
			t.motion = .Drag
			button_event(win, .Left, true, i.ctrl_down)
		} else {
			t.motion = abs(delta.x) > abs(delta.y) ? .Across : .Along
		}
	}
	t.at = at
	if t.motion == .Drag {
		i.mouse_x, i.mouse_y = at.x, at.y
		motion_event(win)
		return
	}
	// Keep the scroll over its original pane, even across a split.
	i.direct_scroll = true
	if t.motion == .Along do delta.x = 0
	else do delta.y = 0
	scroll_event(win, delta / 3)
}

end_touch :: proc(win: ^Window, id: u32) {
	t, i := &win.touch, win.input
	if !t.active || t.id != id do return
	if i != nil {
		i.touch_drag = nil
		switch t.motion {
		case .Still:
			i.mouse_x, i.mouse_y = t.start.x, t.start.y
			button: Button = time.tick_since(t.started) >= 550 * time.Millisecond ? .Right : .Left
			button_event(win, button, true, i.ctrl_down)
			button_event(win, button, false, i.ctrl_down)
		case .Drag:
			button_event(win, .Left, false, i.ctrl_down)
		case .Across, .Along:
		}
	}
	t^ = {}
}

cancel_touch :: proc(win: ^Window) {
	if !win.touch.active do return
	if i := win.input; i != nil {
		i.touch_drag = nil
		if win.touch.motion == .Drag do i.mouse_down, i.mouse_pressed = false, false
		i.mouse_inside = false
	}
	win.touch = {}
	win.needs_redraw = true
}
