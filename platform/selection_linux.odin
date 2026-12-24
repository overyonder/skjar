#+private
package platform

import "base:runtime"
import "core:strings"

// Resolve all selection and drag atoms in one round trip per display.
Selection_Atom :: enum {
	Clipboard,
	Targets,
	Utf8,
	Mime,
	Plain,
	Bytes,
	Incr,
	Uris,
	Aware,
	Enter,
	Leave,
	Position,
	Status,
	Drop,
	Finished,
	Copy,
	Types,
	Selection,
	Files,
}

X11_Transfer :: struct {
	atoms:       [Selection_Atom]u32,
	owned:       string,
	pasting:     bool,
	source:      u32,
	accept:      bool,
	dropping:    u32,
	paste, drop: X11_Chunk,
}

X11_Chunk :: struct {
	stream: bool,
	bytes:  [dynamic]u8,
}

open_selection :: proc(n: ^X11_Window) -> bool {
	names := [Selection_Atom]string {
		.Clipboard = "CLIPBOARD",
		.Targets   = "TARGETS",
		.Utf8      = "UTF8_STRING",
		.Mime      = PLAIN_UTF8,
		.Plain     = PLAIN_TEXT,
		.Bytes     = "_SKJAR_PASTE",
		.Incr      = "INCR",
		.Uris      = URI_LIST,
		.Aware     = "XdndAware",
		.Enter     = "XdndEnter",
		.Leave     = "XdndLeave",
		.Position  = "XdndPosition",
		.Status    = "XdndStatus",
		.Drop      = "XdndDrop",
		.Finished  = "XdndFinished",
		.Copy      = "XdndActionCopy",
		.Types     = "XdndTypeList",
		.Selection = "XdndSelection",
		.Files     = "_SKJAR_FILES",
	}
	atoms := &n.transfer.atoms
	return x11_atoms(&n.wire, ([^]string)(&names)[:len(names)], ([^]u32)(atoms)[:len(atoms)])
}

accept_x11_files :: proc(n: ^X11_Window, enabled: bool) {
	a := &n.transfer.atoms
	if !enabled {
		delete_property(&n.wire, n.window, a[.Aware])
		return
	}
	VERSION :: 5
	change_property_words(&n.wire, n.window, a[.Aware], XA_ATOM, VERSION)
}

close_x11_transfer :: proc(t: ^X11_Transfer) {
	delete(t.owned, runtime.heap_allocator())
	delete(t.paste.bytes)
	delete(t.drop.bytes)
}

x11_copy :: proc(win: ^Window, text: string) -> bool {
	n := &win.native.x11
	t := &n.transfer
	SET_OWNER, GET_OWNER :: 22, 23
	x11_send(&n.wire, SET_OWNER, 0, n.window, t.atoms[.Clipboard], 0)
	// Never report a successful cut if it cannot be served to a peer.
	x11_send(&n.wire, GET_OWNER, 0, t.atoms[.Clipboard])
	r, ok := x11_answer(&n.wire)
	if !ok || bus_u32(&r) != n.window do return false
	delete(t.owned, runtime.heap_allocator())
	t.owned = strings.clone(text, runtime.heap_allocator())
	return true
}

x11_paste :: proc(win: ^Window) {
	n := &win.native.x11
	t := &n.transfer
	a := &t.atoms
	t.pasting, t.paste.stream = true, false
	convert_selection(n, a[.Clipboard], a[.Utf8], a[.Bytes], 0)
}

convert_selection :: proc(n: ^X11_Window, name, target, property, time: u32) {
	CONVERT_SELECTION :: 24
	x11_send(&n.wire, CONVERT_SELECTION, 0, n.window, name, target, property, time)
	flush_x11(&n.wire)
}

serve_selection :: proc(n: ^X11_Window, r: ^X11_Request) {
	d, a := &n.wire, &n.transfer.atoms
	text := n.transfer.owned
	reply := X11_Event {
		selection = {
			time = r.time,
			requestor = r.requestor,
			name = r.name,
			target = r.target,
		},
	}
	reply.kind = .Selection
	if r.name == a[.Clipboard] && text != "" {
		property := r.property if r.property != 0 else r.target
		switch r.target {
		case a[.Targets]:
			change_property_words(d, r.requestor, property, XA_ATOM, a[.Targets], a[.Utf8], a[.Mime], a[.Plain])
			reply.selection.property = property
		case a[.Utf8], a[.Mime], a[.Plain]:
			change_property(d, r.requestor, property, r.target, transmute([]u8)text)
			reply.selection.property = property
		}
	}
	send_event(d, r.requestor, 0, &reply)
	flush_x11(d)
}

// An offer names three types inline or points to XdndTypeList.
offers_files :: proc(n: ^X11_Window, msg: ^X11_Message) -> bool {
	uris := n.transfer.atoms[.Uris]
	if msg.data[1] & 1 == 0 {
		for v in msg.data[2:] do if v == uris do return true
		return false
	}
	p, ok := get_property(&n.wire, n.transfer.source, n.transfer.atoms[.Types], 1 << 14)
	if !ok || p.type != XA_ATOM do return false
	for atom in property_words(p) do if atom == uris do return true
	return false
}

drag_reply :: proc(
	n: ^X11_Window,
	source: u32,
	kind: Selection_Atom,
	accepted: bool,
) {
	a := &n.transfer.atoms
	data := [5]u32{0 = n.window, 1 = u32(accepted)}
	if kind == .Status do data[1] |= 2
	if accepted do data[4 if kind == .Status else 2] = a[.Copy]
	send_message(&n.wire, source, 0, source, a[kind], data)
	flush_x11(&n.wire)
}

x11_drag :: proc(win: ^Window, msg: ^X11_Message) {
	n := &win.native.x11
	t := &n.transfer
	a := &t.atoms
	source := msg.data[0]
	if msg.detail != 32 || source == 0 do return
	if msg.type == a[.Enter] {
		t.source = source
		version := msg.data[1] >> 24
		t.accept =
			win.listener != nil &&
			version >= 3 &&
			t.dropping == 0 &&
			offers_files(n, msg)
		return
	}
	if source != t.source do return
	switch msg.type {
	case a[.Position]:
		drag_reply(n, source, .Status, t.accept)
	case a[.Leave]:
		t.source = 0
	case a[.Drop]:
		t.source = 0
		if !t.accept {
			drag_reply(n, source, .Finished, false)
			return
		}
		t.dropping, t.drop.stream = source, false
		convert_selection(n, a[.Selection], a[.Uris], a[.Files], msg.data[2])
	}
}

// Deleting the property acknowledges each INCR chunk. Do not expose
// a truncated paste or a partial URI to an editor or drop handler.
read_selection :: proc(
	win: ^Window,
	property: u32,
	files: bool,
) {
	n := &win.native.x11
	t := &n.transfer
	a := &t.atoms
	chunk := &t.drop if files else &t.paste
	p: Property
	ok := property != 0
	if ok do p, ok = get_property(&n.wire, n.window, property, MAX_TRANSFER, remove = true)
	if p.left != 0 {
		delete_property(&n.wire, n.window, property)
		ok = false
	}
	if ok &&
	   p.type == a[.Incr] &&
	   !chunk.stream &&
	   p.format == 32 {
		chunk.stream = true
		clear(&chunk.bytes)
		flush_x11(&n.wire)
		return
	}
	expect := a[.Uris] if files else a[.Utf8]
	ok = ok && p.type == expect && p.format == 8
	value := ""
	if ok && chunk.stream {
		if len(p.bytes) != 0 &&
		   len(p.bytes) <= MAX_TRANSFER - len(chunk.bytes) {
			append(&chunk.bytes, ..p.bytes)
			flush_x11(&n.wire)
			return
		}
		if len(p.bytes) == 0 do value = string(chunk.bytes[:])
	} else if ok do value = string(p.bytes)
	chunk.stream = false
	if files {
		drag_reply(
			n,
			t.dropping,
			.Finished,
			drop_uris(win, value),
		)
		t.dropping = 0
	} else {
		t.pasting = false
		finish_paste(win, value)
	}
}

x11_selection_event :: proc(win: ^Window, e: ^X11_Event) {
	n := &win.native.x11
	t := &n.transfer
	a := &t.atoms
	#partial switch e.kind {
	case .Selection_Clear:
		CLEARED :: 3
		if e.words[CLEARED] == a[.Clipboard] {
			delete(t.owned, runtime.heap_allocator())
			t.owned = ""
		}
	case .Selection_Request:
		serve_selection(n, &e.request)
	case .Selection:
		r := &e.selection
		if r.name == a[.Clipboard] &&
		   r.target == a[.Utf8] &&
		   t.pasting {
			read_selection(
				win,
				r.property if r.property == a[.Bytes] else 0,
				false,
			)
		}
		if r.name == a[.Selection] &&
		   r.target == a[.Uris] &&
		   t.dropping != 0 {
			read_selection(
				win,
				r.property if r.property == a[.Files] else 0,
				true,
			)
		}
	case .Property:
		if e.property.deleted do return
		p := e.property.atom
		if p == a[.Bytes] && t.pasting && t.paste.stream do read_selection(win, p, false)
		if p == a[.Files] && t.dropping != 0 && t.drop.stream do read_selection(win, p, true)
	}
}
