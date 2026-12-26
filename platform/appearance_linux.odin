package platform

import "core:sys/linux"

// Subscribe and read on the same connection. Nothing waits for an answer.
// The display poll wakes for a change, even when idle.
Appearance :: struct {
	bus:          Bus,
	access:       Access_Bus,
	fd:           linux.Poll_Fd,
	read, legacy: u32, // The calls that ask for the scheme
	chooser:      ^File_Chooser, // The first of those that are open
	scheme:       enum u32 {
		Default,
		Dark,
		Light,
	},
}

PORTAL          :: "org.freedesktop.portal.Desktop"
PORTAL_PATH     :: "/org/freedesktop/portal/desktop"
PORTAL_SETTINGS :: "org.freedesktop.portal.Settings"
APPEARANCE_NS   :: "org.freedesktop.appearance"
SCHEME_KEY      :: "color-scheme"

@(private)
bus_match :: proc(b: ^Bus, method, path, iface, member: string) {
	w := bus_call(b, BUS, BUS_PATH, BUS, method, "s", answer = false)
	put_u32(&w, 0)
	start := len(b.out)
	for part in ([?]string{"type='signal',sender='", PORTAL, "',path='", path, "',interface='", iface, "',member='", member, "'"}) {
		append(&b.out, part)
	}
	set_u32(&w, start - w.start - 4, u32(len(b.out) - start))
	append(&b.out, 0)
	end_call(&w)
}

@(private = "file")
ask_scheme :: proc(b: ^Bus, method: string) -> u32 {
	w := bus_call(b, PORTAL, PORTAL_PATH, PORTAL_SETTINGS, method, "ss")
	put_string(&w, APPEARANCE_NS)
	put_string(&w, SCHEME_KEY)
	return end_call(&w)
}

@(private = "file")
read_scheme :: proc(win: ^Window, r: ^Bus_Reader) {
	kind := bus_signature(r)
	// Version 1 wrapped the setting in a second variant.
	if kind == "v" do kind = bus_signature(r)
	if kind != "u" do return
	value := bus_u32(r)
	if r.bad do return
	if value > 2 do value = 0
	if u32(win.appearance.scheme) != value {
		win.appearance.scheme = auto_cast value
		win.needs_redraw = true
	}
}

watch_appearance :: proc(win: ^Window) {
	a := &win.appearance
	if !open_bus(&a.bus) {
		watch_access(win)
		return
	}
	bus_match(&a.bus, "AddMatch", PORTAL_PATH, PORTAL_SETTINGS, "SettingChanged")
	a.read = ask_scheme(&a.bus, "ReadOne")
	watch_access(win)
	process_appearance(win)
}

process_appearance :: proc(win: ^Window) {
	a := &win.appearance
	fill_bus(&a.bus)
	for {
		m, size := next_message(&a.bus) or_break
		appearance_message(win, &m)
		drop_message(&a.bus, size)
	}
	if flush_bus(&a.bus) do a.fd = bus_events(&a.bus)
}

@(private = "file")
appearance_message :: proc(win: ^Window, m: ^Bus_Message) {
	a := &win.appearance
	if access_status(win, m) do return
	#partial switch m.kind {
	case .Signal:
		if m.iface == IBUS_CONTEXT {
			input_method_signal(win, m)
		} else if m.member == "Response" && m.iface == REQUEST {
			for p := a.chooser; p != nil; p = p.next {
				if m.path == string(p.request[:p.named]) do chooser_result(p, m)
			}
		} else if m.member == "SettingChanged" && m.contents == "ssv" {
			ns, key := bus_string(&m.body), bus_string(&m.body)
			if ns == APPEARANCE_NS && key == SCHEME_KEY do read_scheme(win, &m.body)
		}
	case .Return:
		if m.reply == a.read || m.reply == a.legacy {
			if m.contents == "v" do read_scheme(win, &m.body)
		} else if !input_method_answer(win, m) do chooser_opened(a.chooser, m)
	case .Error:
		// A portal from before version 2 only has the other name.
		if m.reply == a.read do a.legacy = ask_scheme(&a.bus, "Read")
		else if !input_method_answer(win, m) do chooser_opened(a.chooser, m)
	}
}

stop_appearance :: proc(win: ^Window) {
	end_access(win)
	close_bus(&win.appearance.bus)
}
