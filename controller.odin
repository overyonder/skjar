package skjar

import "core:time"
import "headless"
import "platform"

Pad         :: platform.Pad_Input
Pad_Layout  :: platform.Pad_Layout
Pad_Button  :: platform.Pad_Button
Pad_Buttons :: platform.Pad_Buttons

// Only a navigation press arms repeat. Holding a button while
// switching devices or returning from another window never fires it.
Pad_Motion :: struct {
	direction:       Pad_Buttons,
	pressed, motion: time.Tick,
	delay:           time.Duration,
	scroll:          [2]f32,
	centering:       bool,
	device:          int,
}

pad_arrow :: proc(b: Pad_Buttons) -> Key {
	if .Up in b do return .Up
	if .Down in b do return .Down
	if .Left in b do return .Left
	if .Right in b do return .Right
	return .None
}

pad_motion :: proc(
	p: ^Pad_Motion,
	sample: Pad,
	now: time.Tick,
) -> (
	keys: Pad_Buttons,
	move: Key,
) {
	if !sample.connected {
		p^ = {}
		return
	}
	if p.device != sample.device {
		p^ = {
			device = sample.device,
		}
	}
	p.scroll = {}
	if sample.scroll == {} do p.centering, p.motion = false, {}
	keys = sample.pressed
	p.direction &= sample.held
	arrows := keys & Pad_Buttons{.Up, .Down, .Left, .Right}
	if arrows != {} {
		p.direction, p.pressed, p.delay =
			arrows & sample.held, now, 335 * time.Millisecond
	} else if p.direction != {} &&
	   time.tick_diff(p.pressed, now) >= p.delay {
		arrows = p.direction
		keys += arrows
		p.pressed, p.delay = now, 85 * time.Millisecond
	}
	if sample.scroll != {} && !p.centering {
		dt := f32(1.0 / 60.0)
		if p.motion != {} do dt = clamp(f32(time.tick_diff(p.motion, now)) / f32(time.Second), 0, 0.05)
		p.scroll, p.motion = sample.scroll * (dt * 960), now
	}
	return keys, pad_arrow(arrows)
}

pad_wait :: proc(p: ^Pad_Motion, timeout: i32) -> i32 {
	wait := timeout
	if p.scroll != {} && (wait < 0 || wait > 12) do wait = 12
	if p.direction == {} do return wait
	left := p.delay - time.tick_since(p.pressed)
	ms := i32(
		max(
			0,
			(left + time.Millisecond - 1) / time.Millisecond,
		),
	)
	return wait < 0 ? ms : min(wait, ms)
}

// A pointer warp or a window enter isn't a change of input device.
desktop_action :: proc(i: ^Input) -> bool {
	return(
		i.key_pressed ||
		i.key_count != 0 ||
		i.text_len != 0 ||
		i.mouse_pressed ||
		i.context_pressed ||
		i.scroll_x != 0 ||
		i.scroll_y != 0 ||
		i.zoom_reset ||
		i.zoom_steps != 0 \
	)
}

Controller_Mode :: enum {
	Disabled,
	Input,
	Navigate,
	Keyboard,
}

// The caller may supply a sample for a headless or embedded frame.
// Native desktops own this state when the window opts into controllers.
Controller :: struct {
	sample:     Pad,
	mode:       Controller_Mode,
	active:     bool,
	taken:      Pad_Buttons,
	timing:     Pad_Motion,
	focus:      headless.Focus,
	directions: headless.Directions,
	keyboard:   Keyboard,
}

active_controller :: #force_inline proc(f: ^Frame) -> Pad {
	if f.controller == nil do return {}
	return f.controller.sample
}

controller_input :: proc(
	f: ^Frame,
	p: ^Controller,
	sample: Pad,
	mode: Controller_Mode = .Input,
) {
	f.controller = p
	p.sample, p.mode, p.taken = sample, mode, {}
	if !sample.connected || desktop_action(f.input) {
		if p.keyboard.open && f.input.mouse_pressed {
			f.input.mouse_pressed, f.input.mouse_down =
				false, false
		}
		p.active, p.keyboard, p.timing = false, {}, {}
		p.timing.device, p.timing.centering =
			sample.device, sample.scroll != {}
		return
	}
	if sample.pressed != {} || sample.scroll != {} do p.active = true
	if !p.active || mode == .Input || mode == .Disabled do return
	keys, move := pad_motion(&p.timing, sample, f.now)
	if w := f.window; w != nil {
		if p.timing.direction != {} do redraw_after(w, p.timing.delay - time.tick_diff(p.timing.pressed, f.now))
		if p.timing.scroll != {} do f.animating = true
	}
	accept := platform.pad_accept(sample.layout)
	cancel := platform.pad_cancel(sample.layout)
	if p.keyboard.open {
		p.taken = keys
		op := keyboard_input(
			&p.keyboard,
			f.input,
			keys,
			move,
			accept in keys,
			cancel in keys,
		)
		if op == .Submit do tap(f.input, .Enter)
		if op == .Cancel do tap(f.input, .Escape)
		move = .None
	}
	p.directions = {
		focus  = &p.focus,
		move   = move,
		scroll = p.timing.scroll,
		accept = move ==
			.None && accept in keys && accept not_in p.taken,
		skip   = p.keyboard.open,
	}
	if p.keyboard.open do p.directions.scroll = {}
	if move != .None do p.taken += keys & Pad_Buttons{.Up, .Down, .Left, .Right}
	headless.begin_directions(f, &p.directions)
}

// Finish once after emitting controls. Native presentation calls this
// automatically. Embedded apps can place their own overlays afterwards.
finish_controller :: proc(f: ^Frame) {
	p := f.controller
	if p == nil || f.directions != &p.directions do return
	ring := headless.end_directions(f)
	d := &p.directions
	if !d.accept do p.taken += {platform.pad_accept(p.sample.layout)}
	if d.field.pressed && p.mode == .Keyboard {
		p.keyboard.open = true
		f.animating = true
	}
	if !d.field.active do p.keyboard = {}
	if p.keyboard.open {
		draw_keyboard(f, &p.keyboard, d.field, p.sample.layout)
	} else if ring.w > 0 {
		focus_ring(f, ring)
	} else if r := d.marker; r.w > 0 {
		rect(f, r, .Accent, radius = 2)
	}
	d.field = {}
}

focus_ring :: proc(f: ^Frame, r: Rect) {
	if f.reader != nil do headless.read_focus(f, r)
	for tag, i in ([2]Tag{.Canvas, .Accent}) {
		inset := f32(i * 2) - 1
		x, y := r.x + inset, r.y + inset
		w, h := r.w - 2 * inset, r.h - 2 * inset
		if w < 4 || h < 4 do return
		t := f32(2)
		ink := f.theme.palette[tag]
		push_rect(f, x, y, w, t, ink)
		push_rect(f, x, y + h - t, w, t, ink)
		push_rect(f, x, y, t, h, ink)
		push_rect(f, x + w - t, y, t, h, ink)
	}
}
