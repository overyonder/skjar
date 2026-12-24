#+build linux
package platform

import "core:strings"
import "core:sync"
import "core:sys/linux"

// A marquee belongs to an explicitly chosen external output. A toplevel
// fullscreen request is only a hint and could cover the main window.
// Bind layer-shell v1 on demand and never pass a null wl_output.
Marquee_Layer :: struct {
	output, surface, role, viewport: u32,
	width, height:                   u32,
	key:                             u64,
	mapped:                          bool,
}

Marquee_Frame :: struct {
	// The worker owns the mapping until it hands it over. After attach
	// only wl_buffer.release makes this slot writable again.
	reserved: u32,
	fd:       linux.Fd,
	pixels:   []u32,
	w, h:     int,
	key:      u64,
	buffer:   u32,
	size:     [2]u32,
	inner:    [2]int,
	busy:     bool,
}

Marquee_Output :: struct {
	shm_name, shell_name, shm, shell, refused: u32,
	layer:                                     Marquee_Layer,
	frames:                                    [4]Marquee_Frame, // two with the compositor, one queued, one being written
	pending:                                   ^Marquee_Frame,
}

marquee_count :: proc(win: ^Window) -> int {
	if win == nil do return 0
	return len(win.native.scaling.outputs)
}

marquee_connector :: proc(
	win: ^Window,
	i: int,
) -> (
	name: string,
	inside: bool,
) {
	if i < 0 || i >= marquee_count(win) do return
	o := &win.native.scaling.outputs[i]
	return string(o.connector[:o.length]), o.inside
}

marquee_target :: proc(
	win: ^Window,
	name: string,
) -> (
	t: Marquee_Target,
	issue: string,
) {
	if name == "" do return
	if win == nil do return {}, "Waiting for the main window."
	n := &win.native
	m := &n.marquee
	if n.x11.open {
		if !n.x11.can_show_marquee do return {}, "This X11 display does not support a separate marquee."
	} else if m.shell_name == 0 ||
	   m.shm_name == 0 ||
	   n.scaling.viewporter == 0 {
		return {},
			"This desktop does not support a separate marquee."
	}
	located := false
	for &o, i in n.scaling.outputs {
		located |= o.inside
		if label, _ := marquee_connector(win, i); label != name do continue
		if o.inside do return {}, "Move the main window off this display to show the marquee."
		if t.id != 0 do return {}, "Two displays share this name."
		t = {o.id, int(o.width), int(o.height)}
		if o.rotated do t.w, t.h = t.h, t.w
	}
	if t.id == 0 do return {}, "Waiting for this display to reconnect."
	if t.id == m.refused do return {}, "The desktop closed the marquee. Turn it off and reselect this display."
	if !located || t.w <= 0 || t.h <= 0 do return {}, "Waiting for display information."
	return
}

@(private)
map_marquee :: proc(frame: ^Marquee_Frame) -> bool {
	if frame.pixels != nil do return true
	fd, err := linux.memfd_create("marquee", {.CLOEXEC})
	if err != .NONE do return false
	defer if frame.pixels == nil {
		if problem := linux.close(fd); problem != .NONE do say("Marquee descriptor: error", int(problem))
	}
	if linux.ftruncate(fd, MARQUEE_BYTES) != .NONE do return false
	addr, issue := linux.mmap(
		0,
		MARQUEE_BYTES,
		{.READ, .WRITE},
		{.SHARED},
		fd,
	)
	if issue != .NONE do return false
	frame.fd = fd
	frame.pixels = (cast([^]u32)addr)[:MARQUEE_BYTES / 4]
	return true
}

@(private)
bind_layer_shell :: proc(n: ^Native_Window) -> bool {
	m, w := &n.marquee, &n.wire
	if m.shell == 0 {
		m.shell = wl_alloc_id(w)
		if !wl_send_bind(w, n.registry_id, m.shell_name, "zwlr_layer_shell_v1", 1, m.shell) do return false
	}
	if m.shm == 0 {
		m.shm = wl_alloc_id(w)
		if !wl_send_bind(w, n.registry_id, m.shm_name, "wl_shm", 1, m.shm) do return false
	}
	return true
}

// Wire operations stay on the window thread.
@(private)
open_layer :: proc(
	win: ^Window,
	t: Marquee_Target,
	key: u64,
) -> bool {
	n := &win.native
	m, w := &n.marquee, &n.wire
	if !bind_layer_shell(n) do return false
	l := &m.layer
	l.output, l.key = t.id, key
	l.surface, l.role, l.viewport =
		wl_alloc_id(w), wl_alloc_id(w), wl_alloc_id(w)
	region := wl_alloc_id(w)
	// Use the top layer on this output only. All four anchors with
	// a zero size request the output dimensions. The empty input region
	// and keyboard interactivity NONE leave focus with the active window.
	args: [72]u32
	args[0], args[1], args[2], args[3] =
		l.role, l.surface, t.id, 2
	count := 4
	name := strings.concatenate({string(win.app_id), "-marquee"}, context.temp_allocator)
	if !wl_append_string_words(args[:], &count, name) do return false
	return(
		wl_send_words(
			w,
			n.compositor_id,
			WL_COMPOSITOR_REQ_CREATE_SURFACE,
			{l.surface},
		) &&
		wl_send_words(w, m.shell, 0, args[:count]) &&
		wl_send_words(
			w,
			n.scaling.viewporter,
			WP_VIEWPORTER_REQ_GET_VIEWPORT,
			{l.viewport, l.surface},
		) &&
		wl_send_words(
			w,
			n.compositor_id,
			WL_COMPOSITOR_REQ_CREATE_REGION,
			{region},
		) &&
		wl_send_words(
			w,
			l.surface,
			WL_SURFACE_REQ_SET_INPUT_REGION,
			{region},
		) &&
		wl_send_words(w, region, 0, nil) &&
		wl_send_words(w, l.role, 0, {0, 0}) &&
		wl_send_words(w, l.role, 1, {15}) &&
		wl_send_words(w, l.role, 2, {0xffff_ffff}) &&
		wl_send_words(w, l.role, 4, {0}) &&
		wl_send_words(
			w,
			l.surface,
			WL_SURFACE_REQ_COMMIT,
			nil,
		) \
	)
}

close_layer :: proc(n: ^Native_Window) {
	if n.x11.open {
		close_x11_marquee(n)
		return
	}
	l, w := &n.marquee.layer, &n.wire
	if l.surface != 0 && !w.errored {
		wl_send_words(
			w,
			l.viewport,
			WP_VIEWPORT_REQ_DESTROY,
			nil,
		)
		wl_send_words(w, l.role, 7, nil)
		wl_send_words(w, l.surface, WL_SURFACE_REQ_DESTROY, nil)
	}
	l^ = {}
}

marquee_event :: proc(
	win: ^Window,
	obj, op: u32,
	payload: []u8,
) -> bool {
	n := &win.native
	m, w := &n.marquee, &n.wire
	l := &m.layer
	if obj == l.role {
		switch op {
		case 0:
			// configure
			off := 0
			serial, a := wl_read_u32(payload, &off)
			width, b := wl_read_u32(payload, &off)
			height, c := wl_read_u32(payload, &off)
			if a && b && c {
				if !wl_send_words(w, l.role, 6, {serial}) do win.should_close = true
				for &o in n.scaling.outputs {
					if o.id != l.output do continue
					ow, oh := o.width, o.height
					if o.rotated do ow, oh = oh, ow
					if width == 0 do width = max(1, u32(ow) / max(1, o.scale))
					if height == 0 do height = max(1, u32(oh) / max(1, o.scale))
				}
				l.width, l.height = width, height
				if !wl_send_words(
					   w,
					   l.viewport,
					   WP_VIEWPORT_REQ_SET_DESTINATION,
					   {width, height},
				   ) ||
				   l.mapped &&
					   !wl_send_words(
							   w,
							   l.surface,
							   WL_SURFACE_REQ_COMMIT,
							   nil,
						   ) {
					win.should_close = true
				}
			}
		case 1:
			// closed
			m.refused = l.output
			close_layer(n)
			win.needs_redraw = true
		}
		return true
	}
	if obj == l.surface {
		// Never let the compositor silently relocate artwork onto
		// a different screen during an output change.
		if op == WL_SURFACE_EVT_ENTER {
			off := 0
			if id, ok := wl_read_u32(payload, &off);
			   ok && id != l.output {
				m.refused = l.output
				close_layer(n)
				win.needs_redraw = true
			}
		}
		return true
	}
	if op == WL_BUFFER_EVT_RELEASE {
		for &f in m.frames {
			if obj == f.buffer && f.busy {
				f.busy = false
				return_marquee(&f)
				return true
			}
		}
	}
	return false
}

@(private)
attach_marquee :: proc(
	n: ^Native_Window,
	f: ^Marquee_Frame,
) -> bool {
	w, m := &n.wire, &n.marquee
	size := [2]u32{u32(f.w), u32(f.h)}
	if f.buffer == 0 || f.size != size {
		if f.buffer != 0 && !wl_send_words(w, f.buffer, WL_BUFFER_REQ_DESTROY, nil) do return false
		pool := wl_alloc_id(w)
		f.buffer, f.size = wl_alloc_id(w), size
		if !wl_send_words(
			   w,
			   m.shm,
			   0,
			   {pool, MARQUEE_BYTES},
			   {i32(f.fd)},
		   ) ||
		   !wl_send_words(
				   w,
				   pool,
				   0,
				   {f.buffer, 0, size.x, size.y, size.x * 4, 1},
			   ) ||
		   !wl_send_words(w, pool, 1, nil) {
			return false
		}
	}
	s := m.layer.surface
	return(
		wl_send_words(
			w,
			s,
			WL_SURFACE_REQ_ATTACH,
			{f.buffer, 0, 0},
		) &&
		wl_send_words(
			w,
			s,
			WL_SURFACE_REQ_DAMAGE,
			{0, 0, m.layer.width, m.layer.height},
		) &&
		wl_send_words(w, s, WL_SURFACE_REQ_COMMIT, nil) \
	)
}

// Never wait for another output to finish presenting. Replace queued
// images with the newest one until a previous buffer is released.
present_marquee :: proc(
	win: ^Window,
	target: Marquee_Target,
	key: u64,
) -> bool {
	n := &win.native
	if n.x11.open do return present_x11_marquee(win, target, key)
	m := &n.marquee
	l := &m.layer
	if l.output != target.id || l.key != key do close_layer(n)
	if target.id == 0 || key == 0 {
		return_marquee(sync.atomic_exchange(&m.pending, nil))
		return true
	}
	if sync.atomic_load(&m.pending) == nil do return true
	if l.surface == 0 do return open_layer(win, target, key)
	if l.width == 0 || l.height == 0 do return true
	busy := 0
	for &f in m.frames do if f.busy do busy += 1
	if busy >= 2 do return true
	f := sync.atomic_exchange(&m.pending, nil)
	if f != nil {
		if f.key != key {
			return_marquee(f)
		} else {
			f.busy, l.mapped = true, true
			return attach_marquee(n, f)
		}
	}
	return true
}

stop_marquee :: proc(win: ^Window) {
	if win == nil do return
	win.native.marquee.refused = 0
	hide_marquee(win)
}

hide_marquee :: proc(win: ^Window) {
	if win == nil do return
	m := &win.native.marquee
	close_layer(&win.native)
	return_marquee(sync.atomic_exchange(&m.pending, nil))
}

release_marquee :: proc(n: ^Native_Window) {
	close_layer(n)
	for &f in n.marquee.frames {
		if f.buffer != 0 && !n.wire.errored do wl_send_words(&n.wire, f.buffer, WL_BUFFER_REQ_DESTROY, nil)
		if f.pixels == nil do continue
		if err := linux.munmap(raw_data(f.pixels), MARQUEE_BYTES); err != .NONE do say("Unmap marquee: error", int(err))
		if err := linux.close(f.fd); err != .NONE do say("Close marquee: error", int(err))
	}
}
