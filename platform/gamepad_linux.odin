#+build linux
package platform

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"

// Only event nodes that the kernel says are gamepads are opened. Never grab a controller or read a keyboard. The owner of the
// active surface gets navigation, and only an edge can confirm a choice.
Gamepads :: struct {
	window:          ^Window,
	thread:          ^thread.Thread,
	notify:          linux.Fd,
	lock:            sync.Mutex,
	using stream:    Pad_Stream,
	generation:      u64,
	active, closing: bool,
}

Pad_Axis   :: struct {
	value, low, high, fuzz, flat, resolution: i32,
}
Pad_Event  :: struct {
	stamp:      [2]uintptr,
	kind, code: u16,
	value:      i32,
}
Pad_Device :: struct {
	buttons, held:   Pad_Buttons,
	sticks:          Pad_Axes,
	axes:            [8]Pad_Axis,
	layout:          Pad_Layout,
	scroll:          [2]f32,
	dropped, centre: bool,
}
// Navigation uses the left stick and hat. A guest console also needs
// the independent right stick and triggers (RX, RY, Z and RZ).
PAD_AXES :: [?]u16{0, 1, 0x10, 0x11, 3, 4, 2, 5}
PAD_KEYS := [Pad_Button]u16 {
	.Up            = 0x220,
	.Down          = 0x221,
	.Left          = 0x222,
	.Right         = 0x223,
	.South         = 0x130,
	.East          = 0x131,
	.North         = 0x133,
	.West          = 0x134,
	.Previous      = 0x136,
	.Next          = 0x137,
	.Select        = 0x13a,
	.Start         = 0x13b,
	.Left_Stick    = 0x13d,
	.Right_Stick   = 0x13e,
	.Left_Trigger  = 0x138,
	.Right_Trigger = 0x139,
}

// xpad reports X/Y by letter (BTN_X = BTN_NORTH).
// hid-playstation and hid-nintendo use physical positions.
pad_key_code :: proc(
	layout: Pad_Layout,
	key: Pad_Button,
) -> u16 {
	if layout == .Xbox {
		if key == .North do return PAD_KEYS[.West]
		if key == .West do return PAD_KEYS[.North]
	}
	return PAD_KEYS[key]
}

pad_state :: proc(d: ^Pad_Device) -> (held: Pad_Buttons) {
	held = d.buttons
	for a, i in d.axes[4:6] {
		span := i64(a.high) - i64(a.low)
		pos := 2 * i64(a.value) - i64(a.high) - i64(a.low)
		d.scroll[i] = pad_scroll(pos, span)
		d.sticks.right_stick[i] = normal_axis(pos, span)
	}
	d.centre = d.centre && d.scroll != {}
	if d.centre do d.scroll = {}
	for a, i in d.axes[6:] {
		span := i64(a.high) - i64(a.low)
		at := i64(a.value) - i64(a.low)
		btn: Pad_Button =
			i == 0 ? .Left_Trigger : .Right_Trigger
		d.sticks.triggers[i] = f32(int(btn in d.buttons))
		if span > 0 do d.sticks.triggers[i] = max(0, normal_axis(at, span))
		if span > 0 &&
		   at * 10 > span * (btn in d.held ? 4 : 6) {
			held += {btn}
		}
	}
	for a, i in d.axes[:4] {
		width := i64(a.high) - i64(a.low)
		pos := 2 * i64(a.value) - i64(a.high) - i64(a.low)
		neg: Pad_Button = i % 2 == 0 ? .Left : .Up
		posi: Pad_Button = i % 2 == 0 ? .Right : .Down
		if i < 2 do d.sticks.left_stick[i] = normal_axis(pos, width)
		held += pad_axis(pos, width, neg, posi, d.held)
	}
	return
}

// Linux evdev EVIOCGBIT(EV_KEY), EVIOCGKEY, EVIOCGABS. Seed the
// state without synthesising presses on reconnect or focus transfer.
pad_query :: proc(fd: linux.Fd, op: u32, target: ^$T) -> bool {
	code := u32(0x80004500) | u32(size_of(T)) << 16 | op
	return int(linux.ioctl(fd, code, uintptr(target))) >= 0
}

pad_snapshot :: proc(fd: linux.Fd, d: ^Pad_Device) -> bool {
	keys: [96]u8
	if !pad_query(fd, 0x18, &keys) do return false
	d^ = {
		centre = true,
	}
	// EVIOCGID: bus, vendor, product, version.
	id: [4]u16
	if pad_query(fd, 0x02, &id) {
		d.layout = pad_layout(id[1], id[2])
	}
	if d.layout == .Generic {
		name: [128]u8
		if pad_query(fd, 0x06, &name) {
			title := string(name[:])
			if strings.contains(title, "X-Box") ||
			   strings.contains(title, "Xbox") {
				d.layout = .Xbox
			}
		}
	}
	for btn in Pad_Button {
		code := pad_key_code(d.layout, btn)
		if keys[code / 8] & (1 << uint(code % 8)) != 0 do d.buttons += {btn}
	}
	for code, i in PAD_AXES {
		if !pad_query(fd, 0x40 + u32(code), &d.axes[i]) do d.axes[i] = {}
	}
	d.held = pad_state(d)
	return true
}

pad_events :: proc(
	fd: linux.Fd,
	d: ^Pad_Device,
	events: []Pad_Event,
) -> (
	presses: Pad_Buttons,
	ok: bool,
) {
	for e in events {
		if e.kind == 0 && e.code == 3 do d.dropped = true // SYN_DROPPED
		if d.dropped {
			if e.kind == 0 && e.code == 0 && !pad_snapshot(fd, d) do return {}, false
			continue
		}
		switch e.kind {
		case 0:
			if e.code != 0 do continue
			held := pad_state(d)
			presses += held - d.held
			d.held = held
		case 1:
			for btn in Pad_Button {
				if pad_key_code(d.layout, btn) != e.code do continue
				if e.value == 1 do d.buttons += {btn}
				else if e.value == 0 do d.buttons -= {btn}
				break
			}
		case 3:
			for code, i in PAD_AXES do if code == e.code do d.axes[i].value = e.value
		}
	}
	return presses, true
}

read_pad_events :: proc(
	fd: linux.Fd,
	buffer: []Pad_Event,
) -> (
	events: []Pad_Event,
	ok: bool,
) {
	got, issue := linux.read(fd, mem.slice_to_bytes(buffer))
	if issue == .EINTR || issue == .EAGAIN do return nil, true
	if issue != .NONE ||
	   got <= 0 ||
	   int(got) % size_of(Pad_Event) != 0 {
		if issue != .ENODEV do fmt.eprintln("Reading controller", issue)
		return nil, false
	}
	return buffer[:int(got) / size_of(Pad_Event)], true
}

PAD_FOLDER :: "/dev/input"
PAD_LIMIT  :: 8
Pad_Set   :: struct {
	wait:    [PAD_LIMIT + 2]linux.Poll_Fd,
	devices: [PAD_LIMIT]Pad_Device,
	count:   int,
}

close_pad  :: proc(fd: linux.Fd) {
	if issue := linux.close(fd); issue != .NONE do fmt.eprintln("Closing controller", issue)
}
clear_pads :: proc(set: ^Pad_Set) {
	for slot in set.wait[2:2 + set.count] do if slot.fd >= 0 do close_pad(slot.fd)
	set.count = 0
}

// The kernel lists what each device can do in /sys, so finding the gamepads
// takes no look at a keyboard. The words come highest first.
is_pad :: proc(event: int) -> bool {
	path: [64]u8
	fmt.bprintf(
		path[:len(path) - 1],
		"/sys/class/input/event%d/device/capabilities/key",
		event,
	)
	fd, problem := linux.open(cstring(&path[0]), {.CLOEXEC})
	if problem != .NONE do return false
	defer linux.close(fd)
	text: [256]u8
	size, issue := linux.read(fd, text[:])
	if issue != .NONE do return false
	keys: [12]u64
	words := strings.trim_space(string(text[:size]))
	for &word in keys {
		at := strings.last_index_byte(words, ' ')
		word, _ = strconv.parse_u64_of_base(words[at + 1:], 16)
		if at < 0 do break
		words = words[:at]
	}
	has :: proc(keys: []u64, code: int) -> bool {
		return keys[code / 64] >> uint(code % 64) & 1 != 0
	}
	// BTN_GAMEPAD, and at least one more beside it
	if !has(keys[:], 0x130) || intrinsics.count_ones(keys[4] >> 48) < 2 do return false
	// Some mice, tablets and keyboards claim gamepad buttons as well. These are
	// the signs that udev and libinput know them by.
	for code in 0x110 ..= 0x11f do if has(keys[:], code) do return false
	for code in 0x140 ..= 0x14f do if has(keys[:], code) do return false
	typing := 0
	for code in ([?]int{29, 58, 69, 110, 113, 140, 144, 155, 164, 224}) {
		typing += int(has(keys[:], code))
	}
	return typing < 4
}

discover_pads :: proc(set: ^Pad_Set, arriving: bool) {
	clear_pads(set)
	folder, problem := linux.open(
		PAD_FOLDER,
		{.CLOEXEC, .DIRECTORY},
	)
	if problem != .NONE {
		if problem != .ENOENT do fmt.eprintln("Cannot list controllers", problem)
		return
	}
	defer linux.close(folder)
	EVENT_LIMIT :: 1024
	present: [EVENT_LIMIT]bool
	names: [4096]u8
	for {
		size, issue := linux.getdents(folder, names[:])
		if issue != .NONE || size == 0 do break
		at := 0
		for entry in linux.dirent_iterate_buf(names[:size], &at) {
			name := linux.dirent_name(entry)
			if !strings.has_prefix(name, "event") do continue
			number, ok := strconv.parse_int(name[5:], 10)
			if ok && number >= 0 && number < EVENT_LIMIT do present[number] = true
		}
	}
	for here, number in present {
		if set.count == PAD_LIMIT do break
		if !here || !is_pad(number) do continue
		path: [32]u8
		fmt.bprintf(
			path[:len(path) - 1],
			PAD_FOLDER + "/event%d",
			number,
		)
		fd, err := linux.open(
			cstring(&path[0]),
			{.CLOEXEC, .NONBLOCK, .NOFOLLOW},
		)
		if err != .NONE {
			// The system allows us to read a new controller a moment after it
			// appears. That wakes us again.
			if err == .EACCES && arriving do continue
			if err != .ENOENT && err != .ENODEV do fmt.eprintln("Cannot read controller", cstring(&path[0]), err)
			continue
		}
		if !pad_snapshot(fd, &set.devices[set.count]) {
			close_pad(fd)
			continue
		}
		set.wait[set.count + 2] = {
			fd     = fd,
			events = {.IN},
		}
		set.count += 1
	}
}

publish_pad :: proc(
	p: ^Gamepads,
	set: ^Pad_Set,
	generation: u64,
	slot: int,
	pressed: Pad_Buttons,
	take_over: bool,
	refresh := false,
) {
	sync.mutex_lock(&p.lock)
	if generation != p.generation || !p.active {
		sync.mutex_unlock(&p.lock)
		return
	}
	report: Pad_Input
	if set.count > 0 {
		d := &set.devices[slot]
		report = {
			connected = true,
			layout    = d.layout,
			held      = d.held,
			pressed   = pressed,
			scroll    = d.scroll,
			axes      = d.sticks,
		}
	}
	// Re-enumeration can reuse a slot for another device.
	if refresh do p.input.pressed = {}
	changed := publish_report(
		&p.stream,
		slot,
		report,
		take_over,
	)
	sync.mutex_unlock(&p.lock)
	if changed do wake_window(p.window)
}

pad_thread :: proc(p: ^Gamepads) {
	defer {
		sync.mutex_lock(&p.lock)
		p.input = {}
		sync.mutex_unlock(&p.lock)
		wake_window(p.window)
	}
	set: Pad_Set
	defer clear_pads(&set)
	set.wait[0] = {
		fd     = p.notify,
		events = {.IN},
	}
	watch, problem := linux.inotify_init1({.CLOEXEC, .NONBLOCK})
	if problem == .NONE {
		_, problem = linux.inotify_add_watch(watch, "/dev", {.CREATE})
	}
	defer if watch > 0 do linux.close(watch)
	if problem != .NONE {
		fmt.eprintln(
			"Cannot follow controller connections.",
			problem,
		)
		return
	}
	set.wait[1] = {
		fd     = watch,
		events = {.IN},
	}
	follow_pads(watch)
	refresh, arriving := true, false
	for {
		sync.mutex_lock(&p.lock)
		active, closing, generation :=
			p.active, p.closing, p.generation
		sync.mutex_unlock(&p.lock)
		if closing do return
		if refresh {
			if active do discover_pads(&set, arriving)
			else do clear_pads(&set)
			publish_pad(
				p,
				&set,
				generation,
				0,
				{},
				true,
				refresh = true,
			)
			refresh, arriving = false, false
		}
		n, err := linux.poll(set.wait[:2 + set.count], -1)
		if err == .EINTR do continue
		if err != .NONE || n == 0 {
			fmt.eprintln("Waiting for controller input", err)
			return
		}
		if set.wait[0].revents != {} {
			value: u64
			_, issue := linux.read(
				p.notify,
				mem.byte_slice(&value, size_of(value)),
			)
			if issue != .NONE &&
			   issue != .EINTR &&
			   issue != .EAGAIN {
				fmt.eprintln("Reading controller focus", issue)
				return
			}
			refresh = true
		}
		if set.wait[1].revents != {} {
			if !pads_changed(watch, &arriving) {
				fmt.eprintln(
					"Lost connection to the controller device list.",
				)
				return
			}
			refresh |= arriving
		}
		if refresh || !active do continue
		for slot, i in set.wait[2:2 + set.count] {
			if slot.revents == {} do continue
			if .IN not_in slot.revents {
				refresh = true
				continue
			}
			buf: [64]Pad_Event
			batch, read := read_pad_events(slot.fd, buf[:])
			if !read {
				refresh = true
				continue
			}
			d := &set.devices[i]
			before := d.scroll
			prev := d.sticks
			edges, ok := pad_events(slot.fd, d, batch)
			if !ok {
				refresh = true
				continue
			}
			claim :=
				edges != {} ||
				d.scroll != {} && d.scroll != before ||
				pad_moved(prev, d.sticks)
			publish_pad(p, &set, generation, i, edges, claim)
		}
	}
}

// The folder leaves with its last device and returns with the next, so the
// one above it is watched as well. ATTRIB is when we become allowed to read a
// device.
follow_pads :: proc(watch: linux.Fd) {
	_, problem := linux.inotify_add_watch(
		watch,
		PAD_FOLDER,
		{.CREATE, .DELETE, .ATTRIB},
	)
	if problem != .NONE && problem != .ENOENT do fmt.eprintln("Cannot follow controller connections.", problem)
}

// Take all that inotify has to say. Only event nodes matter, or that it lost
// count of them.
pads_changed :: proc(watch: linux.Fd, changed: ^bool) -> bool {
	for {
		notes: [4096]u8
		size, problem := linux.read(watch, notes[:])
		if problem == .EINTR do continue
		if problem == .EAGAIN do return true
		if problem != .NONE || size <= 0 do return false
		for at := 0; at < size; {
			note: linux.Inotify_Event
			head := int(offset_of(linux.Inotify_Event, name))
			copy(mem.byte_slice(&note, head), notes[at:])
			name := strings.truncate_to_byte(
				string(notes[at + head:][:note.len]),
				0,
			)
			at += head + int(note.len)
			if name == "input" do follow_pads(watch)
			if .Q_OVERFLOW in note.mask || name == "input" || strings.has_prefix(name, "event") do changed^ = true
		}
	}
}

notify_pad :: proc(p: ^Gamepads) {
	value := u64(1)
	for {
		_, err := linux.write(
			p.notify,
			mem.byte_slice(&value, size_of(value)),
		)
		if err == .EINTR do continue
		if err != .NONE && err != .EAGAIN do fmt.eprintln("Signalling controller thread", err)
		return
	}
}

read_gamepads :: proc(
	p: ^Gamepads,
	win: ^Window,
	enabled: bool,
	background := false,
) -> Pad_Input {
	active :=
		enabled &&
		(win.focused || background) &&
		win.native.can_wake
	if p.thread == nil {
		if !active || p.closing do return {}
		fd, err := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
		if err != .NONE {
			fmt.eprintln("Starting gamepad input", err)
			p.closing = true
			return {}
		}
		p.window, p.notify, p.active = win, fd, true
		p.thread = thread.create_and_start_with_poly_data(
			p,
			pad_thread,
		)
		if p.thread == nil {
			close_pad(fd)
			p.closing = true
		}
		return {}
	}
	sync.mutex_lock(&p.lock)
	change := active != p.active
	if change {
		p.active = active
		p.input = {}
		p.generation += 1
	}
	result := p.input
	p.input.pressed = {}
	sync.mutex_unlock(&p.lock)
	if change do notify_pad(p)
	return result
}

close_gamepads :: proc(p: ^Gamepads) {
	if p.thread == nil do return
	sync.mutex_lock(&p.lock)
	p.closing = true
	sync.mutex_unlock(&p.lock)
	notify_pad(p)
	thread.destroy(p.thread)
	close_pad(p.notify)
	p^ = {}
}
