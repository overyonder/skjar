package platform

import "core:fmt"
import "core:mem"
import "core:sync"
import w "core:sys/windows"

// XInput cannot describe a native DualShock, DualSense or
// Switch Pro. Opt in on the window that owns gamepad input.
// Do not register for keyboard, pointer or joystick traffic.
HID_Pad :: struct {
	device:   w.HANDLE,
	layout:   Pad_Layout,
	numbered: ^Numbered_Pad,
	last:     Pad_Input,
	centre:   bool,
}

register_hid_pads :: proc(p: ^Gamepads, enable: bool) {
	win := p.window
	d := w.RAWINPUTDEVICE {
		usUsagePage = 1,
		usUsage     = 5,
		dwFlags     = w.RIDEV_DEVNOTIFY,
		hwndTarget  = win.native.hwnd,
	}
	if enable && p.background do d.dwFlags |= w.RIDEV_INPUTSINK
	if !enable {
		if win.native.pads != p do return
		d.dwFlags, d.hwndTarget = w.RIDEV_REMOVE, nil
		win.native.pads = nil
	}
	if !w.RegisterRawInputDevices(&d, 1, size_of(d)) {
		fmt.eprintln("Registering gamepads", w.GetLastError())
		return
	}
	if enable do win.native.pads = p
}

hid_pad_slot :: proc(p: ^Gamepads, device: w.HANDLE) -> int {
	free_at := len(p.raw)
	for pad, i in p.raw {
		if pad.device == device do return i
		if pad.device == nil do free_at = i
	}
	info: w.RID_DEVICE_INFO
	info.cbSize = size_of(info)
	size := info.cbSize
	if w.GetRawInputDeviceInfoW(
		   device,
		   w.RIDI_DEVICEINFO,
		   &info,
		   &size,
	   ) !=
		   size_of(info) ||
	   info.dwType != w.RIM_TYPEHID {
		return -1
	}
	layout := pad_layout(
		u16(info.hid.dwVendorId),
		u16(info.hid.dwProductId),
	)
	if free_at == len(p.raw) do append(&p.raw, HID_Pad{})
	p.raw[free_at] = {
		device = device,
		layout = layout,
	}
	if layout == .Generic {
		if d := numbered_pad(device); d != nil {
			p.raw[free_at].numbered = d
			p.raw[free_at].layout = .Numbered
		}
	}
	return free_at
}

hid_buttons :: proc(
	bits: u8,
	keys: []Pad_Button,
) -> (
	held: Pad_Buttons,
) {
	for key, i in keys {
		if bits & (1 << uint(i)) != 0 do held += {key}
	}
	return
}

// Ignore feature, sensor and output reports. Offsets include
// the HID report ID and any Bluetooth transport prefix.
hid_pad_report :: proc(
	pad: ^HID_Pad,
	data: []byte,
) -> (
	next: Pad_Input,
	valid: bool,
) {
	if len(data) < 9 && pad.layout != .Numbered do return
	held: Pad_Buttons
	hat := u8(8)
	axes: [4]i64
	triggers: [2]f32
	span: i64
	switch pad.layout {
	case .Numbered:
		held, hat, axes, valid = numbered_report(
			pad.numbered,
			data,
		)
		if !valid do return
		span = 32768
	case .Generic, .Xbox:
		return
	case .DualShock, .DualSense:
		base, buttons := 1, 4
		if pad.layout == .DualShock {
			if data[0] >= 0x11 && data[0] <= 0x19 {
				base = 3
			} else if data[0] != 1 do return
		} else if data[0] == 0x31 {
			base, buttons = 2, 7
		} else if data[0] != 1 {
			return
		} else if len(data) != 10 && len(data) != 78 {
			buttons = 7
		}
		k := base + buttons
		if len(data) < k + 2 do return
		hat = data[k] & 15
		held = hid_buttons(
			data[k] >> 4,
			{.West, .South, .East, .North},
		)
		held += hid_buttons(
			data[k + 1],
			{
				.Previous,
				.Next,
				.Left_Trigger,
				.Right_Trigger,
				.Select,
				.Start,
				.Left_Stick,
				.Right_Stick,
			},
		)
		// The compact Bluetooth report has the buttons at offset
		// four. Enhanced DualSense reports move them after the triggers.
		offset := base + (7 if buttons == 4 else 4)
		if len(data) >= offset + 2 do triggers = {f32(data[offset]) / 255, f32(data[offset + 1]) / 255}
		span = 255
		for &v, i in axes do v = i64(data[base + i]) * 2 - span
	case .Switch:
		if len(data) < 12 do return
		switch data[0] {
		case 0x3f:
			// simple Bluetooth report
			held = hid_buttons(
				data[1],
				{
					.South,
					.East,
					.West,
					.North,
					.Previous,
					.Next,
					.Left_Trigger,
					.Right_Trigger,
				},
			)
			held += hid_buttons(
				data[2],
				{.Select, .Start, .Left_Stick, .Right_Stick},
			)
			hat = data[3]
			span = 32768
			for &v, i in axes {
				j := 4 + i * 2
				v = i64(data[j]) + 256 * i64(data[j + 1]) - span
			}
		case 0x30, 0x31:
			// two packed 12-bit stick pairs
			held = hid_buttons(
				data[3],
				{.West, .North, .South, .East},
			)
			held += hid_buttons(
				data[4],
				{.Select, .Start, .Right_Stick, .Left_Stick},
			)
			held += hid_buttons(
				data[5],
				{.Down, .Up, .Right, .Left},
			)
			held += hid_buttons(
				data[3] >> 6,
				{.Next, .Right_Trigger},
			)
			held += hid_buttons(
				data[5] >> 6,
				{.Previous, .Left_Trigger},
			)
			span = 2048
			for i in 0 ..< 2 {
				j := 6 + i * 3
				x := i64(data[j]) + 256 * i64(data[j + 1] & 15)
				y :=
					i64(data[j + 1] >> 4) +
					16 * i64(data[j + 2])
				axes[2 * i], axes[2 * i + 1] =
					x - span, span - y
			}
		case:
			return
		}
	}
	if hat < 8 {
		hats := [8]Pad_Buttons {
			{.Up},
			{.Up, .Right},
			{.Right},
			{.Right, .Down},
			{.Down},
			{.Down, .Left},
			{.Left},
			{.Left, .Up},
		}
		held += hats[hat]
	}
	last := pad.last
	held += pad_axis(axes[0], span, .Left, .Right, last.held)
	held += pad_axis(axes[1], span, .Up, .Down, last.held)
	if pad.layout != .DualSense && pad.layout != .DualShock {
		triggers = {
			f32(int(.Left_Trigger in held)),
			f32(int(.Right_Trigger in held)),
		}
	}
	next = {
		axes = {
			left_stick = {
				normal_axis(axes[0], span),
				normal_axis(axes[1], span),
			},
			right_stick = {
				normal_axis(axes[2], span),
				normal_axis(axes[3], span),
			},
			triggers = triggers,
		},
		layout = pad.layout,
		connected = true,
		held = held,
		scroll = {
			pad_scroll(axes[2], span),
			pad_scroll(axes[3], span),
		},
	}
	if last.connected do next.pressed = held - last.held
	pad.centre =
		(!last.connected || pad.centre) && next.scroll != {}
	if pad.centre do next.scroll = {}
	return next, true
}

read_hid_pad :: proc(
	p: ^Gamepads,
	msg: u32,
	wp: w.WPARAM,
	lp: w.LPARAM,
) {
	if msg == w.WM_INPUT_DEVICE_CHANGE {
		if wp != 2 do return // GIDC_REMOVAL
		for &pad, i in p.raw {
			if pad.device != w.HANDLE(uintptr(lp)) do continue
			free_numbered_pad(pad.numbered)
			pad = {}
			sync.mutex_lock(&p.lock)
			if p.owner == w.XUSER_MAX_COUNT + i {
				p.input = {}
				p.window.needs_redraw = true
			}
			sync.mutex_unlock(&p.lock)
			break
		}
		return
	}
	if !p.active do return
	header :: size_of(w.RAWINPUTHEADER)
	packet: [(header + 8 + 78 + 7) / 8]u64
	id := w.HRAWINPUT(lp)
	size := u32(size_of(packet))
	bytes := mem.slice_to_bytes(packet[:])
	used := w.GetRawInputData(
		id,
		w.RID_INPUT,
		raw_data(bytes),
		&size,
		header,
	)
	if used == ~u32(0) && size > size_of(packet) {
		bytes = make([]byte, size)
		defer delete(bytes)
		used = w.GetRawInputData(
			id,
			w.RID_INPUT,
			raw_data(bytes),
			&size,
			header,
		)
		if used > size do return
		read_hid_packets(p, bytes[:used])
		return
	}
	if used <= size_of(packet) do read_hid_packets(p, bytes[:used])
}

read_hid_packets :: proc(p: ^Gamepads, bytes: []byte) {
	start :: size_of(w.RAWINPUTHEADER) + 8
	if len(bytes) < start do return
	event := (^w.RAWINPUT)(raw_data(bytes))
	if event.header.dwType != w.RIM_TYPEHID do return
	width := int(event.data.hid.dwSizeHid)
	count := int(event.data.hid.dwCount)
	if width <= 0 || count > (len(bytes) - start) / width do return
	i := hid_pad_slot(p, event.header.hDevice)
	if i < 0 do return
	pad := &p.raw[i]
	for n in 0 ..< count {
		at := start + n * width
		next, ok := hid_pad_report(pad, bytes[at:at + width])
		if !ok do continue
		if pad.last == next do continue
		moved := pad_moved(pad.last.axes, next.axes)
		pad.last = next
		pad.last.pressed = {}
		sync.mutex_lock(&p.lock)
		p.window.needs_redraw |= publish_report(
			&p.stream,
			w.XUSER_MAX_COUNT + i,
			next,
			next.pressed != {} || next.scroll != {} || moved,
		)
		sync.mutex_unlock(&p.lock)
	}
}
