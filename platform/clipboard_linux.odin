#+private
package platform

import "../headless"
import "base:runtime"
import "core:net"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

// Allocate the overflow queue only on a paste from another client.
// Pointer and window dispatch continue while the other process replies.
Paste_Queue :: struct {
	edits:   headless.Input,
	storage: headless.Input_Buffer,
	start:   time.Tick,
}

MAX_TRANSFER :: 16 * 1024 * 1024
URI_LIST     :: "text/uri-list"
PLAIN_UTF8   :: "text/plain;charset=utf-8"
PLAIN_TEXT   :: "text/plain"

read_clipboard :: proc(user: rawptr) -> string {
	win := (^Window)(user)
	// A copy may precede a paste in the same native batch.
	if owned := win.native.x11.transfer.owned; owned != "" do return owned
	if source := win.native.transfer.current; source != nil do return source.text
	return string(win.paste[:])
}

write_clipboard :: proc(user: rawptr, text: string) -> bool {
	win := (^Window)(user)
	if text == "" || len(text) > MAX_TRANSFER do return false
	if win.native.x11.display != nil do return x11_copy(win, text)
	return wayland_copy(win, text)
}

request_paste :: proc(win: ^Window) {
	n := &win.native
	if win.input_storage.pending != nil do return
	clear(&win.paste)
	if n.x11.display != nil {
		if n.x11.transfer.owned != "" do return
		x11_paste(win)
	} else if n.transfer.current != nil || !wayland_paste(win) do return
	if n.queue == nil {
		n.queue = new(Paste_Queue, runtime.heap_allocator())
		n.queue.edits.buffer = &n.queue.storage
	}
	n.queue.start = time.tick_now()
	win.input_storage.pending = &n.queue.edits
}

finish_paste :: proc(win: ^Window, text: string) {
	if win.input_storage.pending == nil do return
	store_paste(win, text)
	win.native.queue.start = {}
	if win.input != nil do headless.resume_edits(win.input)
	win.needs_redraw = true
}

// A stuck selection owner must not hold subsequent keys indefinitely.
// No extra clock reads or timers on the ordinary dispatch path.
paste_timeout :: proc(win: ^Window, timeout: i32) -> i32 {
	q := win.native.queue
	if q == nil || q.start == {} do return timeout
	left :=
		2000 - i32(time.tick_since(q.start) / time.Millisecond)
	if left <= 0 {
		abort_paste(win)
		return 0
	}
	return left if timeout < 0 else min(left, timeout)
}

abort_paste :: proc(win: ^Window) {
	if win.input_storage.pending == nil do return
	win.native.x11.transfer.pasting = false
	cancel_wayland_paste(win)
	finish_paste(win, "")
}

local_uri :: proc(uri: string) -> (string, bool) {
	if !strings.has_prefix(uri, "file://") do return "", false
	value := uri[len("file://"):]
	if strings.has_prefix(value, "localhost/") do value = value[len("localhost"):]
	if len(value) == 0 || value[0] != '/' || strings.contains_any(value, "?#") do return "", false
	path, ok := net.percent_decode(
		value,
		context.temp_allocator,
	)
	if !ok || strings.contains_any(path, "\x00\r\n") || !utf8.valid_string(path) do return "", false
	return path, true
}

drop_uris :: proc(win: ^Window, text: string) -> bool {
	if win.listener == nil do return false
	paths := make([dynamic]string, 0, 4, context.temp_allocator)
	list := text
	for line in strings.split_iterator(&list, "\n") {
		if len(line) == 0 || line[0] == '#' do continue
		uri := strings.trim_suffix(line, "\r")
		if path, ok := local_uri(uri); ok do append(&paths, path)
	}
	if len(paths) == 0 do return false
	win.listener(win, Files_Dropped{paths[:]})
	win.needs_redraw = true
	return true
}

close_transfers :: proc(n: ^Native_Window) {
	if n.queue != nil {
		headless.destroy_input_buffer(&n.queue.storage)
		free(n.queue, runtime.heap_allocator())
	}
	close_x11_transfer(&n.x11.transfer)
	close_wayland_transfer(n)
}
