#+test
package platform

import "../headless"
import "core:strings"
import "core:sys/linux"
import "core:testing"

// Withhold all reads, replace the visible controls many times,
// then start reading again. Only the latest tree may follow the
// stalled frame. Exercise both read and write disconnections.
@(test)
reader_backpressure :: proc(t: ^testing.T) {
	win: Window
	a := &win.appearance.access
	defer end_access(&win)
	frame: headless.Frame
	defer headless.destroy_frame(&frame)
	paint :: proc(w: ^Window, f: ^headless.Frame, label: string) {
		input: headless.Input
		headless.begin_frame(f, &input, 100, 100, {})
		f.reader = w.reader
		headless.reader_frame(w.reader, "Viewer", 100, 100, 1)
		headless.read_button(f, {0,0,90,24}, label)
		headless.publish_reader(w.reader)
		publish_access(w)
	}
	drain :: proc(peer: linux.Fd) -> bool {
		bytes: [8192]u8
		for {
			n, err := linux.recv(peer, bytes[:], {})
			if err == .EAGAIN do return true
			if err == .EINTR do continue
			if err != .NONE || n <= 0 do return false
		}
	}
	for write in ([2]bool{false, true}) {
		pair: [2]linux.Fd
		if !testing.expect(t, linux.socketpair(.UNIX, .STREAM, {}, &pair) == .NONE) do return
		a.bus = {fd = pair[0], open = true}
		a.bus.length = copy(a.bus.name[:], ":1.3")
		a.embed, a.retry = 1, true
		win.reader = headless.new_reader()
		open := true
		defer if open do linux.close(pair[1])
		if !testing.expect(t, nonblocking(pair[0]) && nonblocking(pair[1])) do return
		for step in 0..<10000 {
			paint(&win, &frame, step%2 == 0 ? "Alpha" : "Beta")
			if a.pending do break
		}
		if !testing.expect(t, a.pending && len(a.bus.out) > 0 && len(a.stale) == 3) do return
		queued, identity := len(a.bus.out), a.stale[2]
		for step in 0..<2000 do paint(&win, &frame, step%2 == 0 ? "New" : "Old")
		testing.expect_value(t, len(a.bus.out), queued)
		testing.expect_value(t, a.stale[2], identity)
		if !testing.expect(t, drain(pair[1])) do return
		win.needs_redraw = false
		process_access(&win)
		if !testing.expect(t, win.needs_redraw && drain(pair[1])) do return
		paint(&win, &frame, "Latest")
		bytes: [8192]u8
		n, err := linux.recv(pair[1], bytes[:], {})
		if !testing.expect(t, err == .NONE && n > 0) do return
		wire := string(bytes[:n])
		testing.expect(t, strings.contains(wire, "Latest") && !strings.contains(wire, "New") && !strings.contains(wire, "Old"))
		linux.close(pair[1])
		open = false
		if write {
			paint(&win, &frame, "Disconnected")
		} else {
			process_access(&win)
		}
		if !testing.expect(t, win.reader == nil && !a.bus.open && a.embed == 0 && !a.pending) do return
	}
}

// Disable the reader immediately before opening a portal. Opening
// the chooser from inside a frame can flush calls, but must leave
// the queued disable message for the next dispatch.
@(test)
chooser_during_frame :: proc(t: ^testing.T) {
	pair: [2]linux.Fd
	if !testing.expect(t, linux.socketpair(.UNIX, .STREAM, {}, &pair) == .NONE) do return
	win: Window
	b := &win.appearance.bus
	b^ = {fd = pair[0], open = true}
	b.length = copy(b.name[:], ":1.9")
	defer stop_appearance(&win)
	peer := Bus{fd = pair[1], open = true}
	defer close_bus(&peer)
	if !testing.expect(t, nonblocking(pair[0]) && nonblocking(pair[1])) do return
	win.reader = headless.new_reader()
	r := win.reader
	headless.reader_frame(r, "Viewer", 100, 100, 1)
	w := bus_call(&peer, "", A11Y_PATH, PROPERTIES, "PropertiesChanged", "sa{sv}as", false, .Signal)
	put_string(&w, "org.a11y.Status")
	props := open_array(&w, 8)
	put_option(&w, "IsEnabled", "b")
	put_u32(&w, 0)
	close_array(&w, props)
	close_array(&w, open_array(&w, 4))
	end_call(&w)
	if !testing.expect(t, flush_bus(&peer)) do return
	p: File_Chooser
	defer close_chooser(&p)
	if !testing.expect(t, open_chooser(&p, &win, "", .Open_Folder) == "" && win.reader == r) do return
	headless.publish_reader(r)
	process_appearance(&win)
	testing.expect(t, win.reader == nil)
}
