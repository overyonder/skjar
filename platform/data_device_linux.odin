#+private
package platform

import "base:runtime"
import "core:strings"
import "core:sys/linux"

// One data device per seat. Server-created offers arrive immediately
// before the enter/selection event that identifies their purpose.
Wayland_Offer :: struct {
	id:    u32,
	mime:  string,
	files: bool,
}

Wayland_Source :: struct {
	id:   u32,
	text: string,
	refs: int,
}

Wayland_Transfer :: struct {
	manager, version, device, serial: u32,
	offer, selection, drag:           Wayland_Offer,
	current:                          ^Wayland_Source,
	sources:                          [dynamic]^Wayland_Source,
	pipes:                            [dynamic]Data_Pipe,
}

offer_destroy :: proc(w: ^Wl_Wire, id: u32) {
	if id != 0 do wl_send_words(w, id, 2, nil)
}

release_source :: proc(source: ^Wayland_Source) {
	source.refs -= 1
	if source.refs != 0 do return
	delete(source.text, runtime.heap_allocator())
	free(source, runtime.heap_allocator())
}

close_wayland_transfer :: proc(n: ^Native_Window) {
	t := &n.transfer
	for &p in t.pipes do close_pipe(&p)
	for source in t.sources do release_source(source)
	delete(t.pipes)
	delete(t.sources)
	delete(n.ime.preedit)
	delete(n.ime.commit)
}

wayland_copy :: proc(win: ^Window, text: string) -> bool {
	n := &win.native
	t, w := &n.transfer, &n.wire
	if t.device == 0 || t.serial == 0 do return false
	id := wl_alloc_id(w)
	if !wl_send_words(w, t.manager, 0, []u32{id}) ||
	   !wl_send_string(w, id, 0, PLAIN_UTF8) ||
	   !wl_send_string(w, id, 0, PLAIN_TEXT) ||
	   !wl_send_words(w, t.device, 1, []u32{id, t.serial}) ||
	   !wl_wire_flush(w) {
		return false
	}
	source := new(Wayland_Source, runtime.heap_allocator())
	source^ = {
		id,
		strings.clone(text, runtime.heap_allocator()),
		1,
	}
	append(&t.sources, source)
	t.current = source
	return true
}

wayland_paste :: proc(win: ^Window) -> bool {
	offer := win.native.transfer.selection
	if offer.mime == "" do return false
	return receive_offer(win, offer.id, offer.mime, .Paste)
}

drag_enter :: proc(win: ^Window, payload: []u8) {
	n := &win.native
	t, w := &n.transfer, &n.wire
	off := 0
	serial, _ := wl_read_u32(payload, &off)
	surface, _ := wl_read_u32(payload, &off)
	off += 8 // surface coordinates
	id, ok := wl_read_u32(payload, &off)
	if !ok || id == 0 || id != t.offer.id do return
	t.drag, t.offer = t.offer, {}
	t.drag.files &=
		surface == n.surface_id && win.listener != nil
	words: [8]u32
	words[0] = serial
	count := 1
	if t.drag.files {
		wl_append_string_words(words[:], &count, URI_LIST)
	} else do count += 1 // nullable MIME
	wl_send_words(w, id, 0, words[:count])
	if t.version >= 3 {
		copy_only := u32(t.drag.files)
		wl_send_words(w, id, 4, []u32{copy_only, copy_only})
	}
}

data_device_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	t, w := &win.native.transfer, &win.native.wire
	off := 0
	switch opcode {
	case 0:
		// data_offer
		id, _ := wl_read_u32(payload, &off)
		t.offer = {
			id = id,
		}
	case 1:
		// enter
		drag_enter(win, payload)
	case 2:
		// leave
		offer_destroy(w, t.drag.id)
		t.drag = {}
	case 4:
		// drop transfers the offer to the reader until EOF.
		if !t.drag.files || !receive_offer(win, t.drag.id, URI_LIST, .Drop) do offer_destroy(w, t.drag.id)
		t.drag = {}
	case 5:
		// selection
		offer_destroy(w, t.selection.id)
		t.selection = {}
		id, _ := wl_read_u32(payload, &off)
		if id != 0 && id == t.offer.id do t.selection, t.offer = t.offer, {}
	}
}

transfer_event :: proc(
	win: ^Window,
	id, opcode: u32,
	payload: []u8,
) -> bool {
	t := &win.native.transfer
	if id == t.device {
		data_device_event(win, opcode, payload)
		return true
	}
	off := 0
	if id == t.offer.id {
		if opcode != 0 do return true
		mime, _ := wl_read_string(payload, &off)
		switch mime {
		case URI_LIST:
			t.offer.files = true
		case PLAIN_UTF8:
			t.offer.mime = PLAIN_UTF8
		case "text/plain;charset=UTF-8":
			t.offer.mime = "text/plain;charset=UTF-8"
		case PLAIN_TEXT:
			if t.offer.mime == "" do t.offer.mime = PLAIN_TEXT
		}
		return true
	}
	for source, i in t.sources {
		if id != source.id do continue
		switch opcode {
		case 1:
			// send
			mime, _ := wl_read_string(payload, &off)
			fd := linux.Fd(wl_pop_fd(&win.native.wire))
			if fd >= 0 {
				if (mime == PLAIN_UTF8 || mime == PLAIN_TEXT) &&
				   len(t.pipes) < MAX_PIPES &&
				   nonblocking(fd) {
					source.refs += 1
					append(
						&t.pipes,
						Data_Pipe {
							fd = fd,
							kind = .Send,
							source = source,
						},
					)
				} else do linux.close(fd)
			}
		case 2:
			// cancelled
			wl_send_words(&win.native.wire, id, 1, nil)
			if t.current == source do t.current = nil
			unordered_remove(&t.sources, i)
			release_source(source)
		}
		return true
	}
	return false
}
