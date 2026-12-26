#+private
package platform

import "core:sys/linux"

Native_Dispatcher :: struct {
	fd:      linux.Fd,
	poll:    [dynamic]linux.Poll_Fd,
	offsets: [dynamic]int,
}

_open_dispatcher :: proc(d: ^Dispatcher) -> bool {
	fd, e := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
	if e != .NONE do return false
	d.native.fd = fd
	_reserve_dispatcher(d)
	return true
}

_close_dispatcher :: proc(d: ^Dispatcher) {
	linux.close(d.native.fd)
	delete(d.native.poll)
	delete(d.native.offsets)
}

_reserve_dispatcher :: proc(d: ^Dispatcher) {
	resize(&d.native.poll, 1 + DISPLAY_FDS * len(d.windows))
	resize(&d.native.offsets, 1 + len(d.windows))
}

_wake_dispatcher :: proc(d: ^Dispatcher) {
	signal_fd(d.native.fd)
}

_dispatch :: proc(d: ^Dispatcher, timeout_ms: i32) -> bool {
	pfd := d.native.poll[:]
	offsets := d.native.offsets[:]
	pfd[0] = {
		fd     = d.native.fd,
		events = {.IN},
	}
	count := 1
	timeout := timeout_ms
	for win, i in d.windows {
		offsets[i] = count
		n := &win.native
		fd := n.wire.sock
		if n.x11.open {
			// A question can already have read events that came before its answer.
			if x11_pending(&n.x11.wire) do timeout = 0
			if !flush_x11(&n.x11.wire) do return false
			fd = n.x11.sock
		} else {
			if n.wire.in_len > 0 {
				before := n.wire.in_len
				dispatch_buffered_messages(win)
				if n.wire.in_len != before do timeout = 0
			}
			if !wl_wire_flush(&n.wire) do return false
		}
		timeout = access_timeout(win, paste_timeout(win, timeout))
		count += prepare_display(win, fd, pfd[count:])
	}
	offsets[len(d.windows)] = count
	_, err := linux.poll(pfd[:count], timeout)
	if err != .NONE do return err == .EINTR
	if .IN in pfd[0].revents && !drain_fd(d.native.fd) do return false
	for win, i in d.windows {
		readable, ok := service_display(
			win,
			pfd[offsets[i]:offsets[i + 1]],
		)
		if !ok do return false
		if win.native.x11.open {
			dispatch_x11(win)
		} else if readable && !receive_wayland(win) {
			return false
		}
	}
	return true
}

_set_cursor :: proc(win: ^Window) {
	if win.native.x11.open {
		apply_x11_cursor(win)
	} else {
		apply_wayland_cursor(win)
	}
}

_set_title :: proc(win: ^Window) {
	n := &win.native
	if n.x11.open {
		d := &n.x11.wire
		title := transmute([]u8)string(win.caption)
		change_property(d, n.x11.window, XA_WM_NAME, XA_STRING, title)
		change_property(d, n.x11.window, x11_atom(d, "_NET_WM_NAME"), x11_atom(d, "UTF8_STRING"), title)
		flush_x11(d)
	} else {
		wl_send_string(
			&n.wire,
			n.xdg_toplevel_id,
			XDG_TOPLEVEL_REQ_SET_TITLE,
			string(win.caption),
		)
	}
}

_fix_size :: proc(win: ^Window) {
	n := &win.native
	win.frame.offered -= {.Maximize}
	if n.x11.open {
		w, h := buffer_size(win)
		LEAST, MOST :: 1 << 4, 1 << 5
		change_property_words(&n.x11.wire, n.x11.window, XA_WM_NORMAL_HINTS, XA_WM_SIZE_HINTS, LEAST | MOST, 0, 0, 0, 0, w, h, w, h, 0, 0, 0, 0, 0, 0, 0, 0, 0)
		flush_x11(&n.x11.wire)
	} else {
		wl_send_words(
			&n.wire,
			n.xdg_toplevel_id,
			XDG_TOPLEVEL_REQ_SET_MAX_SIZE,
			win.fixed_size[:],
		)
		wl_send_words(
			&n.wire,
			n.xdg_toplevel_id,
			XDG_TOPLEVEL_REQ_SET_MIN_SIZE,
			win.fixed_size[:],
		)
	}
}

_set_fullscreen :: proc(win: ^Window) {
	n := &win.native
	if n.x11.open {
		if !n.mapped do return
		d := &n.x11.wire
		tell_window_manager(&n.x11, x11_atom(d, "_NET_WM_STATE"), {u32(win.fullscreen), x11_atom(d, "_NET_WM_STATE_FULLSCREEN"), 0, 1, 0})
	} else if win.fullscreen {
		any_output := [1]u32{0}
		wl_send_words(
			&n.wire,
			n.xdg_toplevel_id,
			XDG_TOPLEVEL_REQ_SET_FULLSCREEN,
			any_output[:],
		)
	} else {
		wl_send_words(
			&n.wire,
			n.xdg_toplevel_id,
			XDG_TOPLEVEL_REQ_UNSET_FULLSCREEN,
			nil,
		)
	}
}

_set_visible :: proc(win: ^Window) {
	n := &win.native
	if n.x11.open {
		if !n.mapped do return
		UNMAP_WINDOW :: 10
		if win.hidden do x11_send(&n.x11.wire, UNMAP_WINDOW, 0, n.x11.window)
		else do map_x11_window(&n.x11.wire, n.x11.window)
		flush_x11(&n.x11.wire)
		return
	}
	// xdg-shell discards the surface's role state on unmap. Repeat
	// the empty commit and await a fresh configure before attaching.
	if win.hidden {
		if !n.mapped do return
		n.configured, n.mapped = false, false
		n.pending_w, n.pending_h = 0, 0
		win.timing.callback = 0
		empty: [3]u32
		wl_send_words(
			&n.wire,
			n.surface_id,
			WL_SURFACE_REQ_ATTACH,
			empty[:],
		)
	} else {
		if n.configured do return
		n.shell_frame.size = {}
		_set_title(win)
		wl_send_string(
			&n.wire,
			n.xdg_toplevel_id,
			XDG_TOPLEVEL_REQ_SET_APPID,
			string(win.app_id),
		)
		if win.fixed_size != {} do _fix_size(win)
		if win.fullscreen do _set_fullscreen(win)
	}
	wl_send_words(
		&n.wire,
		n.surface_id,
		WL_SURFACE_REQ_COMMIT,
		nil,
	)
	if win.hidden {
		// Fence off configure events already queued by the compositor
		// without stopping dispatch for any other window.
		n.unmap_cb = wl_alloc_id(&n.wire)
		args := [1]u32{n.unmap_cb}
		wl_send_words(
			&n.wire,
			WL_DISPLAY_ID,
			WL_DISPLAY_REQ_SYNC,
			args[:],
		)
	}
	wl_wire_flush(&n.wire)
}
