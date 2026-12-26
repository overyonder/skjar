package platform

import "core:strconv"
import "core:strings"
import "core:sys/linux"

// Use the desktop's own file chooser on the same session bus
// as the colour scheme. Replies wake the normal display poll.
File_Chooser :: struct {
	window:  ^Window,
	next:    ^File_Chooser,
	method:  u32, // The call that opens it
	request: [256]u8, // Where its answer comes from
	named:   int,
	uri:     [3 * 4096 + 32]u8,
	length:  int,
	issue:   string,
	done:    bool,
}

CHOOSER    :: "org.freedesktop.portal.FileChooser"
REQUEST    :: "org.freedesktop.portal.Request"
NO_CHOOSER :: "Cannot open the system picker. Enter a path instead."

@(private)
chooser_result :: proc(p: ^File_Chooser, m: ^Bus_Message) {
	if p.done do return
	p.window.needs_redraw = true
	p.done, p.issue = true, NO_CHOOSER
	if m.contents != "ua{sv}" do return
	r := &m.body
	code := bus_u32(r)
	if code == 1 && !r.bad do p.issue = "" // Cancel keeps the draft.
	if code != 0 do return
	size := int(bus_u32(r))
	bus_align(r, 8)
	for end := r.at + size; r.at < end && !r.bad; {
		bus_align(r, 8)
		key, kind := bus_string(r), bus_signature(r)
		if key != "uris" {
			bus_skip(r, kind)
			continue
		}
		if kind != "as" || bus_u32(r) == 0 do return
		value := bus_string(r)
		if r.bad do return
		if len(value) > len(p.uri) {
			p.issue = "The selected path is too long."
			return
		}
		p.length = copy(p.uri[:], value)
		p.issue = ""
		return
	}
}

// It has to say that it will answer from where we listen.
@(private)
chooser_opened :: proc(first: ^File_Chooser, m: ^Bus_Message) {
	for p := first; p != nil; p = p.next {
		if p.method != m.reply || p.done do continue
		if m.kind == .Return && m.contents == "o" && bus_string(&m.body) == string(p.request[:p.named]) do return
		p.done, p.issue = true, NO_CHOOSER
		p.window.needs_redraw = true
		return
	}
}

close_chooser :: proc(p: ^File_Chooser) {
	if p.window == nil do return
	a := &p.window.appearance
	for at := &a.chooser; at^ != nil; at = &at^.next {
		if at^ == p {
			at^ = p.next
			break
		}
	}
	if a.bus.open && p.method != 0 {
		request := string(p.request[:p.named])
		if !p.done {
			w := bus_call(&a.bus, PORTAL, request, REQUEST, "Close", answer = false)
			end_call(&w)
		}
		bus_match(&a.bus, "RemoveMatch", request, REQUEST, "Response")
		if flush_bus(&a.bus) do a.fd = bus_events(&a.bus)
	}
	p^ = {}
}

// Listen for the exact request before calling the portal. A fast answer
// may already be queued when the method returns its handle.
open_chooser :: proc(
	p: ^File_Chooser,
	win: ^Window,
	dir: string,
	mode: Chooser_Mode,
	suggested := "",
) -> (
	issue: string,
) {
	close_chooser(p)
	if strings.contains_any(dir, "\x00\r\n") || strings.contains_any(suggested, "/\\\x00\r\n") do return "Enter a valid file name."
	a := &win.appearance
	b := &a.bus
	if !b.open || b.length < 2 do return NO_CHOOSER
	context.allocator = context.temp_allocator
	sender, _ := strings.replace_all(string(b.name[1:b.length]), ".", "_")
	token: [16]u8
	if n, problem := linux.getrandom(token[:], {}); problem != .NONE || n != len(token) do return NO_CHOOSER
	named: [5 + 2 * len(token)]u8
	copy(named[:], "file_")
	for c, i in token do named[5 + 2 * i], named[6 + 2 * i] = 'a' + c >> 4, 'a' + c & 15
	id := string(named[:])
	target := strings.concatenate({PORTAL_PATH, "/request/", sender, "/", id})
	if len(target) > len(p.request) do return NO_CHOOSER
	p.window, p.next, a.chooser = win, a.chooser, p
	p.named = copy(p.request[:], target)
	bus_match(b, "AddMatch", target, REQUEST, "Response")

	save := mode == .Save_File
	w := bus_call(b, PORTAL, PORTAL_PATH, CHOOSER, save ? "SaveFile" : "OpenFile", "ssa{sv}")
	parent := ""
	if win.native.x11.open {
		hex: [20]u8
		parent = strings.concatenate({"x11:", strconv.write_uint(hex[:], u64(win.native.x11.window), 16)})
	}
	put_string(&w, parent)
	put_string(&w, save ? "Save as" : mode == .Open_Folder ? "Choose a folder" : "Choose a file")
	options := open_array(&w, 8)
	put_option(&w, "handle_token", "s")
	put_string(&w, id)
	if save && suggested != "" {
		put_option(&w, "current_name", "s")
		put_string(&w, suggested)
	}
	if mode == .Open_Folder {
		put_option(&w, "directory", "b")
		put_u32(&w, 1)
	}
	if dir != "" {
		// A path is bytes, not text, and ends with a zero.
		put_option(&w, "current_folder", "ay")
		put_u32(&w, u32(len(dir) + 1))
		append(&b.out, dir)
		append(&b.out, 0)
	}
	close_array(&w, options)
	p.method = end_call(&w)
	// A chooser can open during drawing. Only drain replies from
	// the event loop, where a reader may safely be detached.
	if flush_bus(b) do a.fd = bus_events(b)
	return ""
}

// Only paths accessible on this host belong in a local source.
finish_chooser :: proc(
	p: ^File_Chooser,
) -> (
	done: bool,
	file, issue: string,
) {
	if p.window == nil do return
	if !p.done && p.window.appearance.bus.open do return
	defer close_chooser(p)
	if !p.done do return true, "", NO_CHOOSER
	if p.issue != "" || p.length == 0 do return true, "", p.issue
	uri := string(p.uri[:p.length])
	unusable :: "Choose a local file or a mounted folder."
	path, ok := local_uri(uri)
	if !ok do return true, "", unusable
	return true, path, ""
}
