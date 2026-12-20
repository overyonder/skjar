#+private
package platform

import "base:runtime"
import "core:strings"
import x "vendor:x11/xlib"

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
	atoms:       [Selection_Atom]x.Atom,
	owned:       string,
	pasting:     bool,
	source:      x.Window,
	accept:      bool,
	dropping:    x.Window,
	paste, drop: X11_Chunk,
}

X11_Chunk :: struct {
	stream: bool,
	bytes:  [dynamic]u8,
}

open_selection :: proc(n: ^X11_Window) -> bool {
	names := [Selection_Atom]cstring {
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
	a := &n.transfer.atoms
	if !x.InternAtoms(n.display, &names[.Clipboard], len(names), false, &a[.Clipboard]) do return false
	return true
}

accept_x11_files :: proc(n: ^X11_Window, enabled: bool) {
	a := &n.transfer.atoms
	if !enabled {
		x.DeleteProperty(n.display, n.window, a[.Aware])
		return
	}
	version := uint(5)
	x.ChangeProperty(
		n.display,
		n.window,
		a[.Aware],
		x.XA_ATOM,
		32,
		x.PropModeReplace,
		&version,
		1,
	)
}

close_x11_transfer :: proc(t: ^X11_Transfer) {
	delete(t.owned, runtime.heap_allocator())
	delete(t.paste.bytes)
	delete(t.drop.bytes)
}

x11_copy :: proc(win: ^Window, text: string) -> bool {
	n := &win.native.x11
	t := &n.transfer
	// Never report a successful cut if it cannot be served to a peer.
	limit := max(
		x.MaxRequestSize(n.display),
		x.ExtendedMaxRequestSize(n.display),
	)
	if len(text) > (limit - 8) * 4 do return false
	x.SetSelectionOwner(
		n.display,
		t.atoms[.Clipboard],
		n.window,
		x.CurrentTime,
	)
	if x.GetSelectionOwner(n.display, t.atoms[.Clipboard]) != n.window do return false
	delete(t.owned, runtime.heap_allocator())
	t.owned = strings.clone(text, runtime.heap_allocator())
	return true
}

x11_paste :: proc(win: ^Window) {
	n := &win.native.x11
	t := &n.transfer
	a := &t.atoms
	t.pasting, t.paste.stream = true, false
	x.ConvertSelection(
		n.display,
		a[.Clipboard],
		a[.Utf8],
		a[.Bytes],
		n.window,
		x.CurrentTime,
	)
	x.Flush(n.display)
}

serve_selection :: proc(
	n: ^X11_Window,
	r: ^x.XSelectionRequestEvent,
) {
	a := &n.transfer.atoms
	text := n.transfer.owned
	reply: x.XEvent
	reply.xselection = {
		type      = .SelectionNotify,
		display   = n.display,
		requestor = r.requestor,
		selection = r.selection,
		target    = r.target,
		time      = r.time,
	}
	if r.selection == a[.Clipboard] && text != "" {
		property := r.property if r.property != 0 else r.target
		switch r.target {
		case a[.Targets]:
			formats := [4]x.Atom {
				a[.Targets],
				a[.Utf8],
				a[.Mime],
				a[.Plain],
			}
			x.ChangeProperty(
				n.display,
				r.requestor,
				property,
				x.XA_ATOM,
				32,
				x.PropModeReplace,
				&formats,
				len(formats),
			)
			reply.xselection.property = property
		case a[.Utf8], a[.Mime], a[.Plain]:
			x.ChangeProperty(
				n.display,
				r.requestor,
				property,
				r.target,
				8,
				x.PropModeReplace,
				raw_data(text),
				i32(len(text)),
			)
			reply.xselection.property = property
		}
	}
	x.SendEvent(n.display, r.requestor, false, {}, &reply)
	x.Flush(n.display)
}

// An offer names three types inline or points to XdndTypeList.
offers_files :: proc(
	n: ^X11_Window,
	msg: ^x.XClientMessageEvent,
) -> bool {
	a := &n.transfer.atoms
	if msg.data.l[1] & 1 == 0 {
		for v in msg.data.l[2:] do if x.Atom(v) == a[.Uris] do return true
		return false
	}
	actual: x.Atom
	format: i32
	count, after: uint
	data: [^]u8
	err := x.GetWindowProperty(
		n.display,
		n.transfer.source,
		a[.Types],
		0,
		4096,
		false,
		x.XA_ATOM,
		&actual,
		&format,
		&count,
		&after,
		&data,
	)
	if data == nil do return false
	defer x.Free(data)
	if err != 0 || format != 32 || actual != x.XA_ATOM do return false
	for atom in ([^]x.Atom)(data)[:count] do if atom == a[.Uris] do return true
	return false
}

drag_reply :: proc(
	n: ^X11_Window,
	source: x.Window,
	kind: Selection_Atom,
	accepted: bool,
) {
	a := &n.transfer.atoms
	msg: x.XEvent
	r := &msg.xclient
	r.type, r.display, r.window =
		.ClientMessage, n.display, source
	r.format, r.message_type = 32, a[kind]
	r.data.l[0], r.data.l[1] = int(n.window), int(accepted)
	if kind == .Status do r.data.l[1] |= 2
	if accepted do r.data.l[4 if kind == .Status else 2] = int(a[.Copy])
	x.SendEvent(n.display, source, false, {}, &msg)
	x.Flush(n.display)
}

x11_drag :: proc(win: ^Window, msg: ^x.XClientMessageEvent) {
	n := &win.native.x11
	t := &n.transfer
	a := &t.atoms
	source := x.Window(msg.data.l[0])
	if msg.format != 32 || source == 0 do return
	if msg.message_type == a[.Enter] {
		t.source = source
		version := u32(msg.data.l[1]) >> 24
		t.accept =
			win.listener != nil &&
			version >= 3 &&
			t.dropping == 0 &&
			offers_files(n, msg)
		return
	}
	if source != t.source do return
	switch msg.message_type {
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
		x.ConvertSelection(
			n.display,
			a[.Selection],
			a[.Uris],
			a[.Files],
			n.window,
			x.Time(msg.data.l[2]),
		)
		x.Flush(n.display)
	}
}

// Deleting the property acknowledges each INCR chunk. Do not expose
// a truncated paste or a partial URI to an editor or drop handler.
read_selection :: proc(
	win: ^Window,
	property: x.Atom,
	files: bool,
) {
	n := &win.native.x11
	t := &n.transfer
	a := &t.atoms
	chunk := &t.drop if files else &t.paste
	actual: x.Atom
	format: i32
	count, after: uint
	data: [^]u8
	ok :=
		property != 0 &&
		x.GetWindowProperty(
			n.display,
			n.window,
			property,
			0,
			MAX_TRANSFER / 4,
			true,
			0,
			&actual,
			&format,
			&count,
			&after,
			&data,
		) ==
			0
	defer if data != nil do x.Free(data)
	if after != 0 {
		x.DeleteProperty(n.display, n.window, property)
		ok = false
	}
	if ok &&
	   actual == a[.Incr] &&
	   !chunk.stream &&
	   format == 32 {
		chunk.stream = true
		clear(&chunk.bytes)
		x.Flush(n.display)
		return
	}
	expect := a[.Uris] if files else a[.Utf8]
	ok = ok && actual == expect && format == 8
	value := ""
	if ok && chunk.stream {
		if count != 0 &&
		   int(count) <= MAX_TRANSFER - len(chunk.bytes) {
			append(&chunk.bytes, ..data[:count])
			x.Flush(n.display)
			return
		}
		if count == 0 do value = string(chunk.bytes[:])
	} else if ok && count != 0 do value = string(data[:count])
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

x11_selection_event :: proc(win: ^Window, e: ^x.XEvent) {
	n := &win.native.x11
	t := &n.transfer
	a := &t.atoms
	#partial switch e.type {
	case .SelectionClear:
		if e.xselectionclear.selection == a[.Clipboard] {
			delete(t.owned, runtime.heap_allocator())
			t.owned = ""
		}
	case .SelectionRequest:
		serve_selection(n, &e.xselectionrequest)
	case .SelectionNotify:
		r := &e.xselection
		if r.selection == a[.Clipboard] &&
		   r.target == a[.Utf8] &&
		   t.pasting {
			read_selection(
				win,
				r.property if r.property == a[.Bytes] else 0,
				false,
			)
		}
		if r.selection == a[.Selection] &&
		   r.target == a[.Uris] &&
		   t.dropping != 0 {
			read_selection(
				win,
				r.property if r.property == a[.Files] else 0,
				true,
			)
		}
	case .PropertyNotify:
		if e.xproperty.state != .PropertyNewValue do return
		p := e.xproperty.atom
		if p == a[.Bytes] && t.pasting && t.paste.stream do read_selection(win, p, false)
		if p == a[.Files] && t.dropping != 0 && t.drop.stream do read_selection(win, p, true)
	}
}
