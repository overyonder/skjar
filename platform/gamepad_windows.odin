package platform

import "core:sync"
import w "core:sys/windows"
import "core:thread"
import "core:time"

Gamepads :: struct {
	window:          ^Window,
	thread:          ^thread.Thread,
	changed:         w.HANDLE,
	lock:            sync.Mutex,
	using stream:    Pad_Stream,
	raw:             [dynamic]HID_Pad, // window thread only
	raw_enabled:     bool,             // opt in to gamepad WM_INPUT
	background:      bool,             // gamepad only, while a child holds focus
	active, closing: bool,
	generation:      u64,
}

pad_buttons :: proc(
	state: w.XINPUT_GAMEPAD,
	previous: Pad_Buttons,
) -> (
	held: Pad_Buttons,
) {
	b := state.wButtons
	held += pad_axis(
		i64(state.sThumbLX),
		32768,
		.Left,
		.Right,
		previous,
	)
	held += pad_axis(
		i64(state.sThumbLY),
		32768,
		.Down,
		.Up,
		previous,
	)
	if .DPAD_UP in b do held += {.Up}
	if .DPAD_DOWN in b do held += {.Down}
	if .DPAD_LEFT in b do held += {.Left}
	if .DPAD_RIGHT in b do held += {.Right}
	if .A in b do held += {.South}
	if .B in b do held += {.East}
	if .X in b do held += {.West}
	if .Y in b do held += {.North}
	if .LEFT_SHOULDER in b do held += {.Previous}
	if .RIGHT_SHOULDER in b do held += {.Next}
	if .START in b do held += {.Start}
	if .BACK in b do held += {.Select}
	if .LEFT_THUMB in b do held += {.Left_Stick}
	if .RIGHT_THUMB in b do held += {.Right_Stick}
	triggers := [2]w.BYTE {
		state.bLeftTrigger,
		state.bRightTrigger,
	}
	for value, i in triggers {
		btn: Pad_Button =
			i == 0 ? .Left_Trigger : .Right_Trigger
		if value > (btn in previous ? 102 : 153) do held += {btn}
	}
	return
}

// XInput reports up as positive. All UI axes grow down.
xinput_report :: proc(
	state: w.XINPUT_GAMEPAD,
	prev: Pad_Input,
	centre: ^bool,
) -> Pad_Input {
	next := Pad_Input {
		layout = .Xbox,
		axes = {
			left_stick = {
				f32(state.sThumbLX) / 32768,
				-f32(state.sThumbLY) / 32768,
			},
			right_stick = {
				f32(state.sThumbRX) / 32768,
				-f32(state.sThumbRY) / 32768,
			},
			triggers = {
				f32(state.bLeftTrigger) / 255,
				f32(state.bRightTrigger) / 255,
			},
		},
		connected = true,
		held = pad_buttons(state, prev.held),
		scroll = {
			pad_scroll(i64(state.sThumbRX), 32768),
			pad_scroll(-i64(state.sThumbRY), 32768),
		},
	}
	if prev.connected do next.pressed = next.held - prev.held
	centre^ = (!prev.connected || centre^) && next.scroll != {}
	if centre^ do next.scroll = {}
	return next
}

// Queries for disconnected XInput slots may block. Probe for hotplug
// independently of the frame loop and rearm without an edge on focus.
pad_thread :: proc(p: ^Gamepads) {
	slots: [w.XUSER_MAX_COUNT]Pad_Input
	centre: [w.XUSER_MAX_COUNT]bool
	probe: time.Tick
	generation: u64
	for {
		sync.mutex_lock(&p.lock)
		closing, active, current :=
			p.closing, p.active, p.generation
		sync.mutex_unlock(&p.lock)
		if closing do return
		delay: u32 = w.INFINITE
		if active {
			scan :=
				generation != current ||
				time.tick_since(probe) >=
					1800 * time.Millisecond
			if scan do probe = time.tick_now()
			if generation != current do slots = {}
			generation = current
			delay = 1800
			for &prev, i in slots {
				if !prev.connected && !scan do continue
				state: w.XINPUT_STATE
				next: Pad_Input
				if w.XInputGetState(w.XUSER(i), &state) ==
				   .SUCCESS {
					delay = 8
					next = xinput_report(
						state.Gamepad,
						prev,
						&centre[i],
					)
				}
				claim :=
					next.pressed != {} ||
					next.connected &&
						pad_moved(prev.axes, next.axes) ||
					next.scroll != {} &&
						next.scroll != prev.scroll
				prev = next
				prev.pressed = {}
				sync.mutex_lock(&p.lock)
				changed :=
					p.generation == current &&
					publish_report(&p.stream, i, next, claim)
				sync.mutex_unlock(&p.lock)
				if changed do wake_window(p.window)
			}
		}
		if w.WaitForSingleObject(p.changed, delay) == w.WAIT_FAILED do return
	}
}

read_gamepads :: proc(
	p: ^Gamepads,
	win: ^Window,
	enabled: bool,
	background := false,
) -> Pad_Input {
	active := enabled && (win.focused || background)
	if p.thread == nil {
		if !active || p.closing do return {}
		p.changed = w.CreateEventW(nil, false, false, nil)
		if p.changed == nil do return {}
		p.window, p.active, p.generation = win, true, 1
		p.background = background
		if p.raw_enabled do register_hid_pads(p, true)
		p.thread = thread.create_and_start_with_poly_data(
			p,
			pad_thread,
		)
	}
	if p.raw_enabled &&
	   p.background != (enabled && background) {
		p.background = enabled && background
		register_hid_pads(p, true)
	}
	sync.mutex_lock(&p.lock)
	if active != p.active {
		p.active, p.input = active, {}
		for &pad in p.raw do pad.last = {}
		p.generation += 1
		w.SetEvent(p.changed)
	}
	input := p.input
	p.input.pressed = {}
	sync.mutex_unlock(&p.lock)
	return input
}

close_gamepads :: proc(p: ^Gamepads) {
	if p.raw_enabled && p.window != nil {
		register_hid_pads(p, false)
		for pad in p.raw do free_numbered_pad(pad.numbered)
		delete(p.raw)
	}
	if p.thread == nil do return
	sync.mutex_lock(&p.lock)
	p.closing = true
	sync.mutex_unlock(&p.lock)
	w.SetEvent(p.changed)
	thread.destroy(p.thread)
	w.CloseHandle(p.changed)
	p^ = {}
}
