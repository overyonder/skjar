package platform

import "core:os"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "keys"

@(private)
Wayland_IME :: struct {
	manager, id:     u32,
	entered:         bool,
	target, active:  uintptr,
	password:        bool,
	preedit, commit: [dynamic]u8,
	marked:          bool,
}

// A custom editor can identify the focused field with any stable,
// nonzero ID. No surrounding text ever leaves the application.
text_input :: proc(
	win: ^Window,
	target: uintptr,
	password := false,
) {
	ime := &win.native.ime
	if ime.target == target && ime.password == password do return
	if win.native.x11.open {
		ime.target, ime.password = target, password
		focus_input_method(win)
		return
	}
	if ime.id == 0 do return
	ime.target, ime.password = target, password
	if ime.entered do update_text_input(win)
}

@(private)
composition :: proc(win: ^Window, value: string) {
	if win.listener == nil do return
	win.listener(win, Composition{value})
	win.needs_redraw = true
}

@(private)
reset_preedit :: proc(win: ^Window) {
	ime := &win.native.ime
	if ime.marked do composition(win, "")
	ime.marked = false
	clear(&ime.preedit)
	clear(&ime.commit)
}

@(private)
update_text_input :: proc(win: ^Window) {
	w, ime := &win.native.wire, &win.native.ime
	if ime.active != 0 {
		wl_send_words(w, ime.id, 2, nil) // disable
		wl_send_words(w, ime.id, 7, nil) // commit
		reset_preedit(win)
	}
	ime.active = ime.target
	if ime.target == 0 do return
	wl_send_words(w, ime.id, 1, nil) // enable
	if ime.password {
		// hidden_text | sensitive_data, password
		wl_send_words(w, ime.id, 5, []u32{0xc0, 8})
	}
	wl_send_words(w, ime.id, 7, nil)
}

// text-input-v3 changes take effect as a unit on done. The compositor
// receives no surrounding text, so it cannot request edits to that text.
@(private)
text_input_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	ime := &win.native.ime
	off := 0
	switch opcode {
	case 0:
		// enter
		surface, ok := wl_read_u32(payload, &off)
		if !ok || surface != win.native.surface_id do return
		ime.entered = true
		update_text_input(win)
	case 1:
		// leave
		ime.entered, ime.active = false, 0
		reset_preedit(win)
	case 2, 3:
		// preedit_string, commit_string
		if ime.active == 0 do return
		value, ok := wl_read_string(payload, &off)
		if !ok || !utf8.valid_string(value) do return
		dst := &ime.preedit if opcode == 2 else &ime.commit
		clear(dst)
		append(dst, ..transmute([]u8)value)
	case 5:
		// done
		if ime.active == 0 do return
		if ime.marked do composition(win, "")
		commit_text(win, string(ime.commit[:]))
		ime.marked = len(ime.preedit) != 0
		if ime.marked do composition(win, string(ime.preedit[:]))
		clear(&ime.commit)
		clear(&ime.preedit)
	}
}

/*
On X11, IBus and Fcitx both answer to IBus's portal on the session bus. Each
key goes to it first, and comes back if it has no use for it. Keys keep their
order meanwhile.
*/
@(private)
X11_Input_Method :: struct {
	asked:   u32, // The call that makes our context
	path:    [128]u8, // Where that is, once it's there
	length:  int,
	focused: bool,
	waiting: [dynamic]Offered_Key,
}

@(private)
Offered_Key :: struct {
	key:     X11_Pointer,
	call:    u32,
	at:      time.Tick,
	settled: bool,
	taken:   bool,
}

@(private)
IBUS         :: "org.freedesktop.portal.IBus"
@(private)
IBUS_CONTEXT :: "org.freedesktop.IBus.InputContext"

// Typed events are the sign that the program edits text. Then ask, if the
// user's session names an input method.
@(private)
listen_x11 :: proc(win: ^Window) {
	m, b := &win.native.x11.input_method, &win.appearance.bus
	_, _, name := strings.partition(os.get_env("XMODIFIERS", context.temp_allocator), "@im=")
	if !b.open || m.asked != 0 || name == "" || name == "none" || name == "local" do return
	w := bus_call(b, IBUS, "/org/freedesktop/IBus", "org.freedesktop.IBus.Portal", "CreateInputContext", "s")
	put_string(&w, "skjar")
	m.asked = end_call(&w)
	send_to_bus(win)
}

@(private)
send_to_bus :: proc(win: ^Window) {
	a := &win.appearance
	if flush_bus(&a.bus) do a.fd = bus_events(&a.bus)
}

@(private = "file")
call_input_method :: proc(win: ^Window, method: string, contents := "", answer := false) -> Bus_Writer {
	m := &win.native.x11.input_method
	return bus_call(&win.appearance.bus, IBUS, string(m.path[:m.length]), IBUS_CONTEXT, method, contents, answer)
}

@(private)
focus_input_method :: proc(win: ^Window) {
	n, ime := &win.native.x11, &win.native.ime
	m := &n.input_method
	if m.length == 0 do return
	wanted := win.focused && ime.target != 0 && !ime.password
	if wanted == m.focused do return
	m.focused = wanted
	w := call_input_method(win, wanted ? "FocusIn" : "FocusOut")
	end_call(&w)
	if !wanted {
		w = call_input_method(win, "Reset")
		end_call(&w)
		composition(win, "")
	} else {
		// Its list of choices goes under the window.
		TRANSLATE_COORDINATES :: 40
		x11_send(&n.wire, TRANSLATE_COORDINATES, 0, n.window, n.root, two(u32(0), win.native.pixels.y))
		if r, ok := x11_answer(&n.wire); ok {
			r.at += 4
			w = call_input_method(win, "SetCursorLocation", "iiii")
			for _ in 0 ..< 2 do put_u32(&w, u32(i32(i16(x11_u16(&r)))))
			for _ in 0 ..< 2 do put_u32(&w, 1)
			end_call(&w)
		}
	}
	send_to_bus(win)
}

// Whether it has the key now, or has to see an earlier one first
@(private)
offer_to_input_method :: proc(win: ^Window, e: ^X11_Pointer) -> bool {
	m := &win.native.x11.input_method
	if !win.appearance.bus.open do m.length = 0
	if len(m.waiting) > 0 && (m.length == 0 || time.tick_since(m.waiting[0].at) > time.Second) {
		// It has gone, or hangs. Go on without it.
		m.length = 0
		for &it in m.waiting do it.settled = true
		give_back_keys(win)
	}
	if !m.focused && len(m.waiting) == 0 || m.length == 0 do return false
	offered := Offered_Key{key = e^, at = time.tick_now(), settled = !m.focused}
	if m.focused {
		RELEASE :: 1 << 30
		s, _ := keys.key_symbol(&win.native.keyboard.layout, u32(e.detail), x11_modifiers(e.state), int(e.state >> 13 & 3))
		w := call_input_method(win, "ProcessKeyEvent", "uuu", answer = true)
		put_u32(&w, u32(s))
		put_u32(&w, u32(e.detail) - 8)
		put_u32(&w, u32(e.state & 0xff) | (e.kind == .Key_Release ? RELEASE : 0))
		offered.call = end_call(&w)
		send_to_bus(win)
	}
	append(&m.waiting, offered)
	return true
}

@(private = "file")
give_back_keys :: proc(win: ^Window) {
	m := &win.native.x11.input_method
	for len(m.waiting) > 0 && m.waiting[0].settled {
		it := m.waiting[0]
		ordered_remove(&m.waiting, 0)
		if !it.taken do take_x11_key(win, it.key)
	}
	win.needs_redraw = true
}

// Whether the answer was to us
@(private)
input_method_answer :: proc(win: ^Window, msg: ^Bus_Message) -> bool {
	m := &win.native.x11.input_method
	if msg.reply == m.asked && m.asked != 0 {
		if msg.kind != .Return || msg.contents != "o" do return true
		path := bus_string(&msg.body)
		if len(path) > len(m.path) do return true
		m.length = copy(m.path[:], path)
		PREEDIT, FOCUS :: 1, 8
		w := call_input_method(win, "SetCapabilities", "u")
		put_u32(&w, PREEDIT | FOCUS)
		end_call(&w)
		focus_input_method(win)
		return true
	}
	for &it in m.waiting do if it.call == msg.reply && it.call != 0 {
		it.settled = true
		it.taken = msg.kind == .Return && msg.contents == "b" && bus_u32(&msg.body) != 0
		give_back_keys(win)
		return true
	}
	return false
}

@(private)
input_method_signal :: proc(win: ^Window, msg: ^Bus_Message) {
	m, r := &win.native.x11.input_method, &msg.body
	if m.length == 0 || msg.path != string(m.path[:m.length]) do return
	switch msg.member {
	case "CommitText", "UpdatePreeditText", "UpdatePreeditTextWithMode":
		// A text comes with its name, attachments and colours.
		if len(msg.contents) == 0 || msg.contents[0] != 'v' do return
		if bus_signature(r) != "(sa{sv}sv)" do return
		bus_align(r, 8)
		bus_string(r)
		bus_skip(r, "a{sv}")
		text := bus_string(r)
		if msg.member == "CommitText" {
			if !r.bad do commit_text(win, text)
			return
		}
		bus_skip(r, "v")
		bus_u32(r)
		shown := bus_u32(r) != 0
		if !r.bad do composition(win, shown ? text : "")
	case "HidePreeditText":
		composition(win, "")
	}
	win.needs_redraw = true
}
