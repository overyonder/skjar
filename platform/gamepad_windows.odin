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
	input:           Pad_Input,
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
	if state.bLeftTrigger > w.BYTE(w.XINPUT_GAMEPAD_TRIGGER_THRESHOLD) do held += {.Left_Trigger}
	if state.bRightTrigger > w.BYTE(w.XINPUT_GAMEPAD_TRIGGER_THRESHOLD) do held += {.Right_Trigger}
	return
}

// Queries for disconnected XInput slots may block. Probe for hotplug
// independently of the frame loop and rearm without an edge on focus.
pad_thread :: proc(p: ^Gamepads) {
	slots: [w.XUSER_MAX_COUNT]Pad_Buttons
	connected: [w.XUSER_MAX_COUNT]bool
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
			next: Pad_Input
			for &buttons, i in slots {
				if !connected[i] && !scan do continue
				state: w.XINPUT_STATE
				had := connected[i]
				connected[i] =
					w.XInputGetState(w.XUSER(i), &state) ==
					.SUCCESS
				if !connected[i] {
					buttons = {}
					continue
				}
				held := pad_buttons(state.Gamepad, buttons)
				if generation == current && had do next.pressed += held - buttons
				next.connected = true
				next.held += held
				buttons = held
			}
			generation = current
			delay = next.connected ? 8 : 1800
			sync.mutex_lock(&p.lock)
			changed :=
				p.generation == current &&
				(next.held != p.input.held ||
						next.connected != p.input.connected ||
						next.pressed != {})
			if changed {
				next.pressed += p.input.pressed
				p.input = next
			}
			sync.mutex_unlock(&p.lock)
			if changed do wake_window(p.window)
		}
		if w.WaitForSingleObject(p.changed, delay) == w.WAIT_FAILED do return
	}
}

read_gamepads :: proc(
	p: ^Gamepads,
	win: ^Window,
	enabled: bool,
) -> Pad_Input {
	active := enabled && win.focused
	if p.thread == nil {
		if !active || p.closing do return {}
		p.changed = w.CreateEventW(nil, false, false, nil)
		if p.changed == nil do return {}
		p.window, p.active, p.generation = win, true, 1
		p.thread = thread.create_and_start_with_poly_data(
			p,
			pad_thread,
		)
	}
	sync.mutex_lock(&p.lock)
	if active != p.active {
		p.active, p.input = active, {}
		p.generation += 1
		w.SetEvent(p.changed)
	}
	input := p.input
	p.input.pressed = {}
	sync.mutex_unlock(&p.lock)
	return input
}

close_gamepads :: proc(p: ^Gamepads) {
	if p.thread == nil do return
	sync.mutex_lock(&p.lock)
	p.closing = true
	sync.mutex_unlock(&p.lock)
	w.SetEvent(p.changed)
	thread.destroy(p.thread)
	w.CloseHandle(p.changed)
	p^ = {}
}
