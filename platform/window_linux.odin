#+build linux
#+private
/*
Linux event loop and native Wayland backend. The X11 one in
x11_linux.odin shares eventfd wakeups and desktop integration.

Speaks Wayland (`wl_compositor`, `xdg-shell`, `xdg-decoration`,
`wl_seat`, `zwp_linux_dmabuf_v1`, `wp_linux_drm_syncobj_v1`)
directly over a Unix domain socket.
*/
package platform

import "../headless"
import "core:mem"
import "core:os"
import "core:sys/linux"
import "keys"

_VULKAN_LOADER_LIB   :: "libvulkan.so.1"
_VULKAN_SOFTWARE_LIB :: "libvk_swiftshader.so"

MAX_DMABUF_MODIFIERS :: 64
MAX_TRACKED_BUFFERS  :: 16

Buffer_Track :: struct {
	id:       u32,
	released: bool,
}

Native_Window :: struct {
	wire:            Wl_Wire,
	x11:             X11_Window,
	queue:           ^Paste_Queue,
	transfer:        Wayland_Transfer,
	ime:             Wayland_IME,
	pixels:          [2]u32,
	minimized:       bool,
	wake_fd:         linux.Fd,
	can_wake:        bool,
	scaling:         Surface_Scale,
	marquee:         Marquee_Output,
	notice:          Notice,
	shell_frame:     Shell_Frame,
	xrgb_mods:       [MAX_DMABUF_MODIFIERS]u64,
	argb_mods:       [MAX_DMABUF_MODIFIERS]u64,
	fb_table:        []Dmabuf_Format_Entry,
	buffers:         [MAX_TRACKED_BUFFERS]Buffer_Track,
	registry_id:     u32,
	compositor_id:   u32,
	compositor_ver:  u32,
	surface_id:      u32,
	wm_base_id:      u32,
	xdg_surface_id:  u32,
	xdg_toplevel_id: u32,
	deco_mgr_id:     u32,
	decoration_id:   u32,
	dmabuf_id:       u32,
	dmabuf_ver:      u32,
	dmabuf_fb_id:    u32,
	syncobj_mgr_id:  u32,
	syncobj_surf_id: u32,
	seat_id:         u32,
	seat_ver:        u32,
	pointer_id:            u32,
	keyboard_id:           u32,
	touch_id:              u32,
	cursor_shape_mgr_name: u32,
	cursor_shape_mgr_id:   u32,
	cursor_shape_dev_id:   u32,
	pointer_serial:        u32,
	pointer_entered:       bool,
	sync_cb_id:      u32,
	unmap_cb:        u32,
	mapped:          bool,
	pending_w:       u32,
	pending_h:       u32,
	xrgb_mod_count:  u32,
	argb_mod_count:  u32,
	sync_done:       bool,
	configured:      bool,
	dmabuf_fb_done:  bool,
	keyboard:        Keyboard,
}

connect_display :: proc(win: ^Window) -> Window_Error {
	win.native.wire.sock = linux.Fd(-1)

	wl_buf, x11_buf: [256]u8
	wl_disp := os.get_env(wl_buf[:], "WAYLAND_DISPLAY")
	has_x11 := os.get_env(x11_buf[:], "DISPLAY") != ""
	// A Wayland session often advertises both. An explicit X11
	// display takes precedence over probing a default Wayland socket.
	if wl_disp != "" || !has_x11 {
		issue := connect_wayland(win, wl_disp)
		if !has_x11 || issue != .None && win.native.wire.sock >= 0 do return issue
		if issue == .None do return .None
	}
	return connect_x11(win)
}

connect_wayland :: proc(
	win: ^Window,
	display: string,
) -> Window_Error {
	wl_disp := display if display != "" else "wayland-0"
	rt_buf: [256]u8
	path_buf: [256]u8
	sock_path: string
	if len(wl_disp) > 0 && wl_disp[0] == '/' {
		sock_path = wl_disp
	} else {
		rt := os.get_env(rt_buf[:], "XDG_RUNTIME_DIR")
		if len(rt) == 0 {
			return .No_Display_Server
		}
		sock_path = write_text(path_buf[:], rt, "/", wl_disp)
	}

	if !wl_wire_connect(&win.native.wire, sock_path) {
		return(
			.Connect_Failed if display != "" else .No_Display_Server \
		)
	}

	n := &win.native
	w := &n.wire

	n.registry_id = wl_alloc_id(w)
	reg_args := [1]u32{n.registry_id}
	if !wl_send_words(
		w,
		WL_DISPLAY_ID,
		WL_DISPLAY_REQ_GET_REGISTRY,
		reg_args[:],
	) {
		return .Connect_Failed
	}
	if !wayland_roundtrip(win) {
		return .Connect_Failed
	}
	return .None
}

// A command line launch reads output geometry without creating a
// window, getting input or watching the theme.
default_output_size :: proc() -> (int, int) {
	win: Window
	win.native.scaling.only_outputs = true
	defer _close_window(&win)
	if connect_display(&win) != .None do return 0, 0
	if !win.native.x11.open && !wayland_roundtrip(&win) do return 0, 0
	return output_size(&win)
}

_open_window :: proc(
	win: ^Window,
	title: cstring,
	app_id: cstring,
	width: u32,
	height: u32,
	own_frame: bool,
) -> (
	err: Window_Error,
) {
	win^ = Window {
		width  = max(width, 1),
		height = max(height, 1),
		scale  = SCALE_UNIT,
		frame  = {on = own_frame},
	}
	// What a desktop can do that is too old to say
	win.native.shell_frame.can = {.Menu, .Maximize, .Fullscreen, .Minimize}
	offer_buttons(win)
	defer if err != .None {
		_close_window(win)
	}
	if failure := connect_display(win); failure != .None do return failure
	watch_appearance(win)
	n := &win.native
	fd, issue := linux.eventfd(0, {.CLOEXEC, .NONBLOCK})
	if issue != .NONE {
		say("Cannot create window wake event: error", int(issue))
		return .Connect_Failed
	}
	n.wake_fd, n.can_wake = fd, true
	if n.x11.open do return open_x11(win, title, app_id)
	w := &n.wire

	if n.compositor_id == 0 ||
	   n.wm_base_id == 0 ||
	   n.dmabuf_id == 0 {
		return .Missing_Protocol
	}

	if n.seat_id != 0 {
		if t := &n.transfer; t.manager != 0 {
			t.device = wl_alloc_id(w)
			wl_send_words(
				w,
				t.manager,
				1,
				[]u32{t.device, n.seat_id},
			)
		}
		if n.ime.manager != 0 {
			n.ime.id = wl_alloc_id(w)
			wl_send_words(
				w,
				n.ime.manager,
				1,
				[]u32{n.ime.id, n.seat_id},
			)
		}
	}

	// Second roundtrip collects seat capabilities and v3 dmabuf
	// modifier events emitted right after binding globals.
	if !wayland_roundtrip(win) {
		return .Connect_Failed
	}

	n.surface_id = wl_alloc_id(w)
	surf_args := [1]u32{n.surface_id}
	if !wl_send_words(
		w,
		n.compositor_id,
		WL_COMPOSITOR_REQ_CREATE_SURFACE,
		surf_args[:],
	) {
		return .Surface_Failed
	}

	if !request_surface_scale(n) do return .Surface_Failed

	n.xdg_surface_id = wl_alloc_id(w)
	xs_args := [2]u32{n.xdg_surface_id, n.surface_id}
	if !wl_send_words(
		w,
		n.wm_base_id,
		XDG_WM_BASE_REQ_GET_XDG_SURFACE,
		xs_args[:],
	) {
		return .Surface_Failed
	}

	n.xdg_toplevel_id = wl_alloc_id(w)
	tl_args := [1]u32{n.xdg_toplevel_id}
	if !wl_send_words(
		w,
		n.xdg_surface_id,
		XDG_SURFACE_REQ_GET_TOPLEVEL,
		tl_args[:],
	) {
		return .Surface_Failed
	}

	if !wl_send_string(
		w,
		n.xdg_toplevel_id,
		XDG_TOPLEVEL_REQ_SET_TITLE,
		string(title),
	) {
		return .Surface_Failed
	}
	if !wl_send_string(
		w,
		n.xdg_toplevel_id,
		XDG_TOPLEVEL_REQ_SET_APPID,
		string(app_id),
	) {
		return .Surface_Failed
	}

	if n.deco_mgr_id != 0 {
		n.decoration_id = wl_alloc_id(w)
		deco_args := [2]u32{n.decoration_id, n.xdg_toplevel_id}
		wl_send_words(
			w,
			n.deco_mgr_id,
			ZXDG_DECO_MGR_REQ_GET_DECORATION,
			deco_args[:],
		)
		mode_args := [1]u32{own_frame ? ZXDG_DECO_MODE_CLIENT : ZXDG_DECO_MODE_SERVER}
		wl_send_words(
			w,
			n.decoration_id,
			ZXDG_DECO_REQ_SET_MODE,
			mode_args[:],
		)
	}

	if n.dmabuf_ver >= 4 {
		n.dmabuf_fb_id = wl_alloc_id(w)
		fb_args := [2]u32{n.dmabuf_fb_id, n.surface_id}
		wl_send_words(
			w,
			n.dmabuf_id,
			ZWP_DMABUF_REQ_GET_SURFACE_FEEDBACK,
			fb_args[:],
		)
	} else {
		n.dmabuf_fb_done = true
	}

	// Empty commit triggers initial xdg_surface.configure.
	wl_send_words(w, n.surface_id, WL_SURFACE_REQ_COMMIT, nil)

	for (!n.configured || !n.dmabuf_fb_done) &&
	    !win.should_close {
		if !wayland_roundtrip(win) {
			return .Configure_Failed
		}
	}

	if n.dmabuf_fb_id != 0 {
		wl_send_words(
			w,
			n.dmabuf_fb_id,
			ZWP_FEEDBACK_REQ_DESTROY,
			nil,
		)
		n.dmabuf_fb_id = 0
	}
	delete(n.fb_table)
	n.fb_table = nil

	// Initial configure establishes starting size, not a resize.
	win.resized = false
	win.needs_redraw = true
	return .None
}

_close_window :: proc(win: ^Window) {
	stop_appearance(win)
	close_keyboard(&win.native.keyboard)
	n := &win.native
	w := &n.wire

	close_transfers(n)
	hide_notice(win)
	release_marquee(n)
	if n.x11.open do close_x11(n)
	if w.sock >= 0 && !w.errored {
		release_frame(n)
		if n.cursor_shape_dev_id != 0 {
			wl_send_words(
				w,
				n.cursor_shape_dev_id,
				WP_CURSOR_SHAPE_DEV_REQ_DESTROY,
				nil,
			)
		}
		if n.cursor_shape_mgr_id != 0 {
			wl_send_words(
				w,
				n.cursor_shape_mgr_id,
				WP_CURSOR_SHAPE_MGR_REQ_DESTROY,
				nil,
			)
		}
		if n.touch_id != 0 && n.seat_ver >= 3 {
			wl_send_words(w, n.touch_id, WL_TOUCH_REQ_RELEASE, nil)
		}
		if n.pointer_id != 0 && n.seat_ver >= 3 {
			wl_send_words(
				w,
				n.pointer_id,
				WL_POINTER_REQ_RELEASE,
				nil,
			)
		}
		if n.keyboard_id != 0 && n.seat_ver >= 3 {
			wl_send_words(
				w,
				n.keyboard_id,
				WL_KEYBOARD_REQ_RELEASE,
				nil,
			)
		}
		if n.seat_id != 0 && n.seat_ver >= 5 {
			wl_send_words(
				w,
				n.seat_id,
				WL_SEAT_REQ_RELEASE,
				nil,
			)
		}
		if n.dmabuf_fb_id != 0 {
			wl_send_words(
				w,
				n.dmabuf_fb_id,
				ZWP_FEEDBACK_REQ_DESTROY,
				nil,
			)
		}
		if n.syncobj_surf_id != 0 {
			wl_send_words(
				w,
				n.syncobj_surf_id,
				WP_SYNCOBJ_SURF_REQ_DESTROY,
				nil,
			)
		}
		if n.syncobj_mgr_id != 0 {
			wl_send_words(
				w,
				n.syncobj_mgr_id,
				WP_SYNCOBJ_MGR_REQ_DESTROY,
				nil,
			)
		}
		if n.dmabuf_id != 0 {
			wl_send_words(
				w,
				n.dmabuf_id,
				ZWP_DMABUF_REQ_DESTROY,
				nil,
			)
		}
		if n.decoration_id != 0 {
			wl_send_words(
				w,
				n.decoration_id,
				ZXDG_DECO_REQ_DESTROY,
				nil,
			)
		}
		if n.deco_mgr_id != 0 {
			wl_send_words(
				w,
				n.deco_mgr_id,
				ZXDG_DECO_MGR_REQ_DESTROY,
				nil,
			)
		}
		if n.xdg_toplevel_id != 0 {
			wl_send_words(
				w,
				n.xdg_toplevel_id,
				XDG_TOPLEVEL_REQ_DESTROY,
				nil,
			)
		}
		if n.xdg_surface_id != 0 {
			wl_send_words(
				w,
				n.xdg_surface_id,
				XDG_SURFACE_REQ_DESTROY,
				nil,
			)
		}
		release_surface_scale(n)
		if n.surface_id != 0 {
			wl_send_words(
				w,
				n.surface_id,
				WL_SURFACE_REQ_DESTROY,
				nil,
			)
		}
		if n.wm_base_id != 0 {
			wl_send_words(
				w,
				n.wm_base_id,
				XDG_WM_BASE_REQ_DESTROY,
				nil,
			)
		}
		wl_wire_flush(w)
	}

	if n.can_wake {
		if err := linux.close(n.wake_fd); err != .NONE do say("Cannot close window wake event: error", int(err))
	}
	delete(n.fb_table)
	n.fb_table = nil
	delete(n.scaling.outputs)
	wl_wire_close(w)
	win.native = {}
	win.native.wire.sock = linux.Fd(-1)
}

_wake_window :: proc(win: ^Window) {
	if win != nil && win.native.can_wake do signal_fd(win.native.wake_fd)
}

signal_fd :: proc(fd: linux.Fd) {
	value := u64(1)
	for {
		_, issue := linux.write(
			fd,
			mem.byte_slice(&value, size_of(value)),
		)
		if issue == .EINTR do continue
		if issue != .NONE && issue != .EAGAIN do say("Window wake event: error", int(issue))
		break
	}
}

_poll_events :: proc(win: ^Window) -> bool {
	return _wait_events(win, 0)
}

_wait_events :: proc(win: ^Window, timeout_ms: i32) -> bool {
	if win.native.x11.open do return pump_x11(win, timeout_ms)
	return pump_wayland_socket(win, timeout_ms = timeout_ms)
}

_window_dmabuf_modifiers :: proc(
	win: ^Window,
) -> (
	drm_format: u32,
	modifiers: []u64,
) {
	n := &win.native
	if n.xrgb_mod_count > 0 {
		return DRM_FORMAT_XRGB8888,
			n.xrgb_mods[:n.xrgb_mod_count]
	}
	if n.argb_mod_count > 0 {
		return DRM_FORMAT_ARGB8888,
			n.argb_mods[:n.argb_mod_count]
	}
	return DRM_FORMAT_XRGB8888, nil
}

_window_has_explicit_sync :: proc(win: ^Window) -> bool {
	return win.native.syncobj_mgr_id != 0
}

_create_dmabuf_buffer :: proc(
	win: ^Window,
	fd: i32,
	width: u32,
	height: u32,
	drm_format: u32,
	modifier: u64,
	planes: []Dmabuf_Plane,
) -> (
	buf_id: u32,
	ok: bool,
) {
	n := &win.native
	w := &n.wire
	if n.dmabuf_id == 0 || len(planes) == 0 || fd < 0 {
		return 0, false
	}

	params_id := wl_alloc_id(w)
	cp_args := [1]u32{params_id}
	if !wl_send_words(
		w,
		n.dmabuf_id,
		ZWP_DMABUF_REQ_CREATE_PARAMS,
		cp_args[:],
	) {
		return 0, false
	}

	mod_hi := u32(modifier >> 32)
	mod_lo := u32(modifier & 0xffff_ffff)
	fd_arr := [1]i32{fd}

	for plane, idx in planes {
		add_args := [5]u32 {
			u32(idx),
			plane.offset,
			plane.stride,
			mod_hi,
			mod_lo,
		}
		if !wl_send_words(
			w,
			params_id,
			ZWP_PARAMS_REQ_ADD,
			add_args[:],
			fd_arr[:],
		) {
			return 0, false
		}
	}

	buf_id = wl_alloc_id(w)
	im_args := [5]u32 {
		buf_id,
		width,
		height,
		drm_format,
		0, // flags = 0
	}
	if !wl_send_words(
		w,
		params_id,
		ZWP_PARAMS_REQ_CREATE_IMMED,
		im_args[:],
	) {
		return 0, false
	}

	wl_send_words(w, params_id, ZWP_PARAMS_REQ_DESTROY, nil)
	if !wl_wire_flush(w) {
		return 0, false
	}

	track_buffer(n, buf_id)
	return buf_id, true
}

track_buffer :: proc(n: ^Native_Window, id: u32) {
	for &b in n.buffers do if b.id == 0 {
		b = {
			id       = id,
			released = true,
		}
		break
	}
}

_destroy_dmabuf_buffer :: proc(win: ^Window, buf_id: u32) {
	if buf_id == 0 {
		return
	}
	n := &win.native
	for &b in n.buffers {
		if b.id == buf_id {
			b = {}
			break
		}
	}
	if n.wire.sock >= 0 && !n.wire.errored {
		wl_send_words(
			&n.wire,
			buf_id,
			WL_BUFFER_REQ_DESTROY,
			nil,
		)
		wl_wire_flush(&n.wire)
	}
}

_import_syncobj_timeline :: proc(
	win: ^Window,
	fd: i32,
) -> (
	timeline_id: u32,
	ok: bool,
) {
	n := &win.native
	if n.syncobj_mgr_id == 0 || fd < 0 {
		return 0, false
	}
	timeline_id = wl_alloc_id(&n.wire)
	args := [1]u32{timeline_id}
	fds := [1]i32{fd}
	if !wl_send_words(
		&n.wire,
		n.syncobj_mgr_id,
		WP_SYNCOBJ_MGR_REQ_IMPORT_TIMELINE,
		args[:],
		fds[:],
	) {
		return 0, false
	}
	return timeline_id, true
}

_destroy_syncobj_timeline :: proc(
	win: ^Window,
	timeline_id: u32,
) {
	if timeline_id == 0 {
		return
	}
	n := &win.native
	if n.wire.sock >= 0 && !n.wire.errored {
		wl_send_words(
			&n.wire,
			timeline_id,
			WP_SYNCOBJ_TIMELINE_REQ_DESTROY,
			nil,
		)
		wl_wire_flush(&n.wire)
	}
}

_present_dmabuf :: proc(
	win: ^Window,
	buf_id: u32,
	width: u32,
	height: u32,
	acquire_tl: u32,
	acquire_pt: u64,
	release_tl: u32,
	release_pt: u64,
	changed: [4]u32,
) -> bool {
	n := &win.native
	if n.x11.open {
		show_x11_window(win)
		if n.x11.wire.sock < 0 || n.x11.window == 0 || len(n.x11.shared) == 0 || buf_id == 0 do return false
		one := int(width) * int(height) * 4
		start := int(buf_id - 1) * one
		if one <= 0 || start < 0 || start + one > len(n.x11.shared) do return false
		y0 := changed != {} ? int(changed[1]) : 0
		y1 := changed != {} ? min(int(height), int(changed[1] + changed[3])) : int(height)
		if y0 < y1 do put_image_rows(&n.x11.wire, n.x11.window, n.x11.shared[start:][:one], int(width), y0, y1)
		return flush_x11(&n.x11.wire)
	}
	w := &n.wire
	if w.sock < 0 || w.errored || n.surface_id == 0 {
		return false
	}

	if !set_buffer_scale(win) || !surround_window(win) do return false
	attach_args := [3]u32{buf_id, 0, 0}
	if !wl_send_words(
		w,
		n.surface_id,
		WL_SURFACE_REQ_ATTACH,
		attach_args[:],
	) {
		return false
	}

	dmg_op := WL_SURFACE_REQ_DAMAGE
	dmg_args := [4]u32{0, 0, width, height}
	if n.compositor_ver >= 4 {
		dmg_op = WL_SURFACE_REQ_DAMAGE_BUFFER
		if changed != {} do dmg_args = changed
	} else {
		dmg_args[2], dmg_args[3] = win.width, win.height
	}
	if !wl_send_words(w, n.surface_id, dmg_op, dmg_args[:]) {
		return false
	}

	if n.syncobj_mgr_id != 0 &&
	   acquire_tl != 0 &&
	   release_tl != 0 {
		if n.syncobj_surf_id == 0 {
			n.syncobj_surf_id = wl_alloc_id(w)
			so_args := [2]u32{n.syncobj_surf_id, n.surface_id}
			if !wl_send_words(
				w,
				n.syncobj_mgr_id,
				WP_SYNCOBJ_MGR_REQ_GET_SURFACE,
				so_args[:],
			) {
				return false
			}
		}
		acq_args := [3]u32 {
			acquire_tl,
			u32(acquire_pt >> 32),
			u32(acquire_pt & 0xffff_ffff),
		}
		if !wl_send_words(
			w,
			n.syncobj_surf_id,
			WP_SYNCOBJ_SURF_REQ_SET_ACQUIRE,
			acq_args[:],
		) {
			return false
		}
		rel_args := [3]u32 {
			release_tl,
			u32(release_pt >> 32),
			u32(release_pt & 0xffff_ffff),
		}
		if !wl_send_words(
			w,
			n.syncobj_surf_id,
			WP_SYNCOBJ_SURF_REQ_SET_RELEASE,
			rel_args[:],
		) {
			return false
		}
	} else {
		for &b in n.buffers {
			if b.id == buf_id {
				b.released = false
				break
			}
		}
	}

	if !request_frame(win) do return false
	if !wl_send_words(
		w,
		n.surface_id,
		WL_SURFACE_REQ_COMMIT,
		nil,
	) {
		return false
	}
	n.mapped = true
	return wl_wire_flush(w)
}

_buffer_is_released :: proc(win: ^Window, buf_id: u32) -> bool {
	for b in win.native.buffers {
		if b.id == buf_id {
			return b.released
		}
	}
	return true
}

@(private = "file")
wayland_roundtrip :: proc(win: ^Window) -> bool {
	n := &win.native
	w := &n.wire

	n.sync_cb_id = wl_alloc_id(w)
	n.sync_done = false
	args := [1]u32{n.sync_cb_id}
	if !wl_send_words(
		w,
		WL_DISPLAY_ID,
		WL_DISPLAY_REQ_SYNC,
		args[:],
	) {
		return false
	}
	if !wl_wire_flush(w) {
		return false
	}

	for !n.sync_done && !w.errored {
		_, ok := wl_wire_recv(w, nonblock = false)
		if !ok {
			return false
		}
		dispatch_buffered_messages(win)
	}
	return !w.errored
}

@(private = "file")
pump_wayland_socket :: proc(
	win: ^Window,
	timeout_ms: i32,
) -> bool {
	w := &win.native.wire
	if w.sock < 0 || w.errored {
		return false
	}

	waiting := win.timing.callback != 0
	dispatch_buffered_messages(win)
	if !wl_wire_flush(w) {
		win.should_close = true
		return false
	}

	if timeout_ms != 0 &&
	   (win.should_close ||
			   win.resized ||
			   ((win.needs_redraw || waiting) &&
					   win.timing.callback == 0)) {
		return true
	}

	readable, ok := poll_display(win, w.sock, timeout_ms)
	if !ok {
		w.errored = true
		return false
	}
	if !readable do return true
	return receive_wayland(win)
}

receive_wayland :: proc(win: ^Window) -> bool {
	w := &win.native.wire
	for {
		got, received := wl_wire_recv(w, nonblock = true)
		if !received {
			win.should_close = true
			return false
		}
		if !got do break
		dispatch_buffered_messages(win)
		if w.errored do break
	}
	wl_wire_flush(w)
	return !w.errored
}

// Native events, desktop portal replies and worker completions all
// wake the same poll. Only the relevant backend reads its socket.
poll_display :: proc(
	win: ^Window,
	fd: linux.Fd,
	timeout_ms: i32,
) -> (
	readable, ok: bool,
) {
	pfd: [DISPLAY_FDS]linux.Poll_Fd
	timeout := access_timeout(win, paste_timeout(win, timeout_ms))
	count := prepare_display(win, fd, pfd[:])
	n, perr := linux.poll(pfd[:count], timeout)
	if perr == .EINTR || n <= 0 do return false, perr == .NONE || perr == .EINTR
	return service_display(win, pfd[:count])
}

prepare_display :: proc(
	win: ^Window,
	fd: linux.Fd,
	pfd: []linux.Poll_Fd,
) -> int {
	pfd[0] = {
		fd     = fd,
		events = {.IN},
	}
	count := 1
	if win.appearance.bus.open {
		pfd[count] = win.appearance.fd
		count += 1
	}
	if a := &win.appearance.access.bus; a.open {
		pfd[count] = bus_events(a)
		if len(a.out) >= BUS_LONGEST do pfd[count].events = {.OUT}
		count += 1
	}
	count += prepare_pipes(win, pfd[count:])
	if win.native.can_wake {
		pfd[count] = {
			fd     = win.native.wake_fd,
			events = {.IN},
		}
		count += 1
	}
	return count
}

drain_fd :: proc(fd: linux.Fd) -> bool {
	value: u64
	for {
		_, problem := linux.read(
			fd,
			mem.byte_slice(&value, size_of(value)),
		)
		if problem != .EINTR do return problem == .NONE || problem == .EAGAIN
	}
}

service_display :: proc(
	win: ^Window,
	pfd: []linux.Poll_Fd,
) -> (
	readable, ok: bool,
) {
	has_bus := win.appearance.bus.open
	has_access := win.appearance.access.bus.open
	if has_access && pfd[1 + int(has_bus)].revents != {} do process_access(win)
	if has_bus && pfd[1].revents != {} do process_appearance(win)
	if win.native.can_wake && .IN in pfd[len(pfd) - 1].revents {
		if !drain_fd(win.native.wake_fd) do return false, false
		win.needs_redraw |= win.redraw_on_wake
	}
	if len(win.native.transfer.pipes) > 0 do service_pipes(win, pfd[1 + int(has_bus) + int(has_access):])
	revents := pfd[0].revents
	if (.ERR in revents) ||
	   (.HUP in revents) ||
	   (.NVAL in revents) {
		win.should_close = true
		return false, false
	}
	return .IN in revents, true
}

dispatch_buffered_messages :: proc(win: ^Window) {
	w := &win.native.wire
	consumed := 0

	for consumed + 8 <= w.in_len {
		obj_id := (cast(^u32)&w.in_buf[consumed])^
		size_op := (cast(^u32)&w.in_buf[consumed + 4])^
		msg_size := int(size_op >> 16)
		opcode := size_op & 0xffff

		if msg_size < 8 || (msg_size & 3) != 0 {
			say("wayland: invalid message of size", int(msg_size))
			w.errored = true
			win.should_close = true
			break
		}
		if consumed + msg_size > w.in_len {
			break
		}

		payload := w.in_buf[consumed + 8:consumed + msg_size]
		consumed += msg_size
		dispatch_event(win, obj_id, opcode, payload)
		if w.errored {
			break
		}
	}

	if consumed > 0 {
		rem := w.in_len - consumed
		if rem > 0 {
			mem.copy(&w.in_buf[0], &w.in_buf[consumed], rem)
		}
		w.in_len = rem
	}
}

@(private = "file")
dispatch_event :: proc(
	win: ^Window,
	obj_id: u32,
	opcode: u32,
	payload: []u8,
) {
	n := &win.native
	w := &n.wire

	if obj_id == win.timing.callback &&
	   opcode == WL_CALLBACK_EVT_DONE {
		win.timing.callback = 0
		return
	}
	when PROFILE_UI {
		if receive_timing(&win.timing, obj_id, opcode, payload) do return
	}

	if obj_id == WL_DISPLAY_ID {
		switch opcode {
		case WL_DISPLAY_EVT_DELETE_ID:
			off := 0
			id, ok := wl_read_u32(payload, &off)
			if ok && len(w.free_ids) < cap(w.free_ids) do append(&w.free_ids, id)
		case WL_DISPLAY_EVT_ERROR:
			off := 0
			err_obj, _ := wl_read_u32(payload, &off)
			err_code, _ := wl_read_u32(payload, &off)
			err_msg, _ := wl_read_string(payload, &off)
			say("wayland: protocol error", int(err_code), "for object", int(err_obj), err_msg)
			w.errored = true
			win.should_close = true
		}
		return
	}

	if n.unmap_cb != 0 {
		if obj_id == n.unmap_cb &&
		   opcode == WL_CALLBACK_EVT_DONE {
			n.unmap_cb = 0
			return
		}
		// An in-flight configure belongs to the previous mapping.
		// Acknowledging its serial after unmap is a protocol error.
		if obj_id == n.xdg_surface_id || (obj_id == n.xdg_toplevel_id && opcode == XDG_TOPLEVEL_EVT_CONFIGURE) do return
	}

	if obj_id == n.sync_cb_id && n.sync_cb_id != 0 {
		if opcode == WL_CALLBACK_EVT_DONE {
			n.sync_done = true
			n.sync_cb_id = 0
		}
		return
	}

	if obj_id == n.registry_id {
		handle_registry_event(win, opcode, payload)
		return
	}
	if obj_id == n.surface_id ||
	   obj_id == n.scaling.fractional {
		surface_scale_event(win, obj_id, opcode, payload)
		return
	}
	if obj_id == n.wm_base_id {
		if opcode == XDG_WM_BASE_EVT_PING {
			off := 0
			if serial, ok := wl_read_u32(payload, &off); ok {
				pong := [1]u32{serial}
				wl_send_words(
					w,
					n.wm_base_id,
					XDG_WM_BASE_REQ_PONG,
					pong[:],
				)
			}
		}
		return
	}
	if obj_id == n.xdg_surface_id {
		handle_xdg_surface_event(win, opcode, payload)
		return
	}
	if obj_id == n.xdg_toplevel_id {
		handle_xdg_toplevel_event(win, opcode, payload)
		return
	}
	if obj_id == n.decoration_id && n.decoration_id != 0 {
		off := 0
		if mode, ok := wl_read_u32(payload, &off); ok && opcode == ZXDG_DECO_EVT_CONFIGURE {
			n.shell_frame.served = mode == ZXDG_DECO_MODE_SERVER
		}
		return
	}
	if obj_id == n.dmabuf_id {
		handle_dmabuf_v3_event(win, opcode, payload)
		return
	}
	if obj_id == n.dmabuf_fb_id && n.dmabuf_fb_id != 0 {
		handle_dmabuf_feedback_event(win, opcode, payload)
		return
	}
	if obj_id == n.seat_id && n.seat_id != 0 {
		handle_seat_event(win, opcode, payload)
		return
	}
	if obj_id == n.pointer_id && n.pointer_id != 0 {
		handle_pointer_event(win, opcode, payload)
		return
	}
	if obj_id == n.touch_id && n.touch_id != 0 {
		handle_touch_event(win, opcode, payload)
		return
	}
	if obj_id == n.keyboard_id && n.keyboard_id != 0 {
		handle_keyboard_event(win, opcode, payload)
		return
	}
	if obj_id == n.ime.id && n.ime.id != 0 {
		text_input_event(win, opcode, payload)
		return
	}
	if n.transfer.device != 0 && transfer_event(win, obj_id, opcode, payload) do return
	if n.notice.role != 0 && notice_event(win, obj_id, opcode, payload) do return
	if n.marquee.shell != 0 && marquee_event(win, obj_id, opcode, payload) do return
	if opcode <= WL_OUTPUT_EVT_NAME &&
	   len(n.scaling.outputs) > 0 {
		output_event(win, obj_id, opcode, payload)
	}

	for &b in n.buffers {
		if b.id == obj_id && opcode == WL_BUFFER_EVT_RELEASE {
			b.released = true
			return
		}
	}
}

@(private = "file")
handle_registry_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	if opcode == WL_REGISTRY_EVT_GLOBAL_REMOVE {
		off := 0
		if name, ok := wl_read_u32(payload, &off); ok {
			n := &win.native
			m := &n.marquee
			if name == m.shm_name do m.shm_name, m.shm = 0, 0
			if name == m.shell_name do m.shell_name, m.shell = 0, 0
			if name == n.cursor_shape_mgr_name {
				n.cursor_shape_mgr_name = 0
				n.cursor_shape_mgr_id = 0
				n.cursor_shape_dev_id = 0
			}
			remove_output(win, name)
		}
		return
	}
	if opcode != WL_REGISTRY_EVT_GLOBAL {
		return
	}
	off := 0
	name, ok1 := wl_read_u32(payload, &off)
	iface, ok2 := wl_read_string(payload, &off)
	ver, ok3 := wl_read_u32(payload, &off)
	if !ok1 || !ok2 || !ok3 {
		return
	}

	n := &win.native
	w := &n.wire

	if n.scaling.only_outputs && iface != "wl_output" do return
	switch iface {
	case "wp_presentation":
		when PROFILE_UI {
			win.timing.manager = wl_alloc_id(w)
			wl_send_bind(
				w,
				n.registry_id,
				name,
				iface,
				min(ver, 2),
				win.timing.manager,
			)
		}
	case "wl_compositor":
		v := min(ver, 6)
		n.compositor_id = wl_alloc_id(w)
		n.compositor_ver = v
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			v,
			n.compositor_id,
		)
	case "wp_fractional_scale_manager_v1":
		n.scaling.manager = wl_alloc_id(w)
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			1,
			n.scaling.manager,
		)
	case "wp_viewporter":
		n.scaling.viewporter = wl_alloc_id(w)
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			1,
			n.scaling.viewporter,
		)
	case "wp_cursor_shape_manager_v1":
		n.cursor_shape_mgr_name = name
		n.cursor_shape_mgr_id = wl_alloc_id(w)
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			1,
			n.cursor_shape_mgr_id,
		)
		ensure_cursor_shape_device(win)
	case "wl_shm":
		n.marquee.shm_name = name
	case "wl_subcompositor":
		n.shell_frame.manager = wl_alloc_id(w)
		wl_send_bind(w, n.registry_id, name, iface, 1, n.shell_frame.manager)
	case "zwlr_layer_shell_v1":
		n.marquee.shell_name = name
	case "wl_output":
		if ver >= 2 {
			id := wl_alloc_id(w)
			v := min(ver, 4)
			wl_send_bind(w, n.registry_id, name, iface, v, id)
			append(
				&n.scaling.outputs,
				Scale_Output {
					name = name,
					id = id,
					version = v,
					scale = 1,
				},
			)
		}
	case "xdg_wm_base":
		v := min(ver, 5)
		n.wm_base_id = wl_alloc_id(w)
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			v,
			n.wm_base_id,
		)
	case "zxdg_decoration_manager_v1":
		v := min(ver, 1)
		n.deco_mgr_id = wl_alloc_id(w)
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			v,
			n.deco_mgr_id,
		)
	case "zwp_linux_dmabuf_v1":
		v := min(ver, 4)
		n.dmabuf_id = wl_alloc_id(w)
		n.dmabuf_ver = v
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			v,
			n.dmabuf_id,
		)
	case "wp_linux_drm_syncobj_manager_v1":
		v := min(ver, 1)
		n.syncobj_mgr_id = wl_alloc_id(w)
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			v,
			n.syncobj_mgr_id,
		)
	case "wl_data_device_manager":
		t := &n.transfer
		t.manager, t.version = wl_alloc_id(w), min(3, ver)
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			t.version,
			t.manager,
		)
	case "zwp_text_input_manager_v3":
		n.ime.manager = wl_alloc_id(w)
		wl_send_bind(
			w,
			n.registry_id,
			name,
			iface,
			1,
			n.ime.manager,
		)
	case "wl_seat":
		if n.seat_id == 0 {
			v := min(ver, 5)
			n.seat_id = wl_alloc_id(w)
			n.seat_ver = v
			wl_send_bind(
				w,
				n.registry_id,
				name,
				iface,
				v,
				n.seat_id,
			)
		}
	case:
		// It has protocols of its own. The environment also names it to a desktop inside it.
		HYPRLAND :: "hyprland_"
		if len(iface) > len(HYPRLAND) && iface[:len(HYPRLAND)] == HYPRLAND do n.shell_frame.hyprland = true
	}
}

@(private = "file")
handle_xdg_surface_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	if opcode != XDG_SURFACE_EVT_CONFIGURE {
		return
	}
	off := 0
	serial, ok := wl_read_u32(payload, &off)
	if !ok {
		return
	}

	n := &win.native
	apply_states(win)
	if n.pending_w > 0 && n.pending_h > 0 {
		if n.pending_w != win.width ||
		   n.pending_h != win.height {
			win.width = n.pending_w
			win.height = n.pending_h
			resized(win)
		}
	}
	n.pending_w = 0
	n.pending_h = 0
	n.configured = true
	win.needs_redraw = true

	ack := [1]u32{serial}
	wl_send_words(
		&n.wire,
		n.xdg_surface_id,
		XDG_SURFACE_REQ_ACK_CONFIGURE,
		ack[:],
	)
}

@(private = "file")
handle_xdg_toplevel_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	switch opcode {
	case XDG_TOPLEVEL_EVT_CONFIGURE:
		off := 0
		w, ok1 := wl_read_i32(payload, &off)
		h, ok2 := wl_read_i32(payload, &off)
		if ok1 && ok2 && w > 0 && h > 0 {
			win.native.pending_w = u32(w)
			win.native.pending_h = u32(h)
		}
		read_states(win, payload, &off)
	case XDG_TOPLEVEL_EVT_CLOSE:
		close_request(win)
	case XDG_TOPLEVEL_EVT_CAPABILITIES:
		read_capabilities(win, payload)
	}
}

@(private = "file")
add_dmabuf_modifier :: proc(
	n: ^Native_Window,
	format: u32,
	mod: u64,
) {
	if mod == DRM_FORMAT_MOD_INVALID {
		return
	}
	if format == DRM_FORMAT_XRGB8888 {
		for i in 0 ..< n.xrgb_mod_count {
			if n.xrgb_mods[i] == mod {
				return
			}
		}
		if n.xrgb_mod_count < MAX_DMABUF_MODIFIERS {
			n.xrgb_mods[n.xrgb_mod_count] = mod
			n.xrgb_mod_count += 1
		}
	} else if format == DRM_FORMAT_ARGB8888 {
		for i in 0 ..< n.argb_mod_count {
			if n.argb_mods[i] == mod {
				return
			}
		}
		if n.argb_mod_count < MAX_DMABUF_MODIFIERS {
			n.argb_mods[n.argb_mod_count] = mod
			n.argb_mod_count += 1
		}
	}
}

@(private = "file")
handle_dmabuf_v3_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	if opcode != ZWP_DMABUF_EVT_MODIFIER {
		return
	}
	off := 0
	format, ok1 := wl_read_u32(payload, &off)
	mod_hi, ok2 := wl_read_u32(payload, &off)
	mod_lo, ok3 := wl_read_u32(payload, &off)
	if !ok1 || !ok2 || !ok3 {
		return
	}
	mod := (u64(mod_hi) << 32) | u64(mod_lo)
	add_dmabuf_modifier(&win.native, format, mod)
}

@(private = "file")
handle_dmabuf_feedback_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	n := &win.native
	switch opcode {
	case ZWP_FEEDBACK_EVT_FORMAT_TABLE:
		fd := wl_pop_fd(&n.wire)
		off := 0
		size, ok := wl_read_u32(payload, &off)
		if fd < 0 {
			return
		}
		defer linux.close(linux.Fd(fd))
		if !ok || size < size_of(Dmabuf_Format_Entry) {
			return
		}
		addr, merr := linux.mmap(
			0,
			uint(size),
			{.READ},
			{.PRIVATE},
			linux.Fd(fd),
			0,
		)
		if merr != .NONE || addr == nil {
			return
		}
		defer linux.munmap(addr, uint(size))

		count := int(size) / size_of(Dmabuf_Format_Entry)
		delete(n.fb_table)
		n.fb_table = make([]Dmabuf_Format_Entry, count)
		mem.copy(
			raw_data(n.fb_table),
			addr,
			count * size_of(Dmabuf_Format_Entry),
		)

	case ZWP_FEEDBACK_EVT_TRANCHE_FORMATS:
		off := 0
		raw, ok := wl_read_array(payload, &off)
		if !ok || len(n.fb_table) == 0 {
			return
		}
		idx_count := len(raw) / 2
		for i in 0 ..< idx_count {
			idx := int((cast(^u16)&raw[i * 2])^)
			if idx >= 0 && idx < len(n.fb_table) {
				e := n.fb_table[idx]
				add_dmabuf_modifier(n, e.format, e.modifier)
			}
		}

	case ZWP_FEEDBACK_EVT_DONE:
		n.dmabuf_fb_done = true
	}
}

@(private = "file")
handle_seat_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	if opcode != WL_SEAT_EVT_CAPABILITIES {
		return
	}
	off := 0
	caps, ok := wl_read_u32(payload, &off)
	if !ok {
		return
	}

	n := &win.native
	w := &n.wire

	has_touch := caps & WL_SEAT_CAPABILITY_TOUCH != 0
	if has_touch && n.touch_id == 0 {
		n.touch_id = wl_alloc_id(w)
		wl_send_words(w, n.seat_id, WL_SEAT_REQ_GET_TOUCH, {n.touch_id})
	} else if !has_touch && n.touch_id != 0 {
		cancel_touch(win)
		if n.seat_ver >= 3 do wl_send_words(w, n.touch_id, WL_TOUCH_REQ_RELEASE, nil)
		n.touch_id = 0
	}
	has_ptr := (caps & WL_SEAT_CAPABILITY_POINTER) != 0
	if has_ptr && n.pointer_id == 0 {
		n.pointer_id = wl_alloc_id(w)
		args := [1]u32{n.pointer_id}
		wl_send_words(
			w,
			n.seat_id,
			WL_SEAT_REQ_GET_POINTER,
			args[:],
		)
		ensure_cursor_shape_device(win)
	} else if !has_ptr && n.pointer_id != 0 {
		if n.cursor_shape_dev_id != 0 {
			wl_send_words(
				w,
				n.cursor_shape_dev_id,
				WP_CURSOR_SHAPE_DEV_REQ_DESTROY,
				nil,
			)
			n.cursor_shape_dev_id = 0
		}
		n.pointer_entered = false
		if n.seat_ver >= 3 {
			wl_send_words(
				w,
				n.pointer_id,
				WL_POINTER_REQ_RELEASE,
				nil,
			)
		}
		n.pointer_id = 0
	}

	has_kbd := (caps & WL_SEAT_CAPABILITY_KEYBOARD) != 0
	if has_kbd && n.keyboard_id == 0 {
		n.keyboard_id = wl_alloc_id(w)
		args := [1]u32{n.keyboard_id}
		wl_send_words(
			w,
			n.seat_id,
			WL_SEAT_REQ_GET_KEYBOARD,
			args[:],
		)
	} else if !has_kbd && n.keyboard_id != 0 {
		if n.seat_ver >= 3 {
			wl_send_words(
				w,
				n.keyboard_id,
				WL_KEYBOARD_REQ_RELEASE,
				nil,
			)
		}
		n.keyboard_id = 0
		keyboard_focus(win, false)
		close_keyboard(&n.keyboard)
	}
}

@(private = "file")
wayland_cursor_shape :: proc(cursor: headless.Cursor) -> u32 {
	switch cursor {
	case .Default:
		return WP_CURSOR_SHAPE_DEFAULT
	case .Pointer:
		return WP_CURSOR_SHAPE_POINTER
	case .Text:
		return WP_CURSOR_SHAPE_TEXT
	case .Resize_EW:
		return WP_CURSOR_SHAPE_EW_RESIZE
	case .Resize_NS:
		return WP_CURSOR_SHAPE_NS_RESIZE
	case .Resize_NWSE:
		return WP_CURSOR_SHAPE_NWSE_RESIZE
	case .Resize_NESW:
		return WP_CURSOR_SHAPE_NESW_RESIZE
	case .Move:
		return WP_CURSOR_SHAPE_MOVE
	case .Grab:
		return WP_CURSOR_SHAPE_GRAB
	case .Grabbing:
		return WP_CURSOR_SHAPE_GRABBING
	case .Not_Allowed:
		return WP_CURSOR_SHAPE_NOT_ALLOWED
	}
	return WP_CURSOR_SHAPE_DEFAULT
}

@(private = "file")
ensure_cursor_shape_device :: proc(win: ^Window) {
	n := &win.native
	w := &n.wire
	if w.sock < 0 || w.errored do return
	if n.cursor_shape_mgr_id == 0 || n.pointer_id == 0 || n.cursor_shape_dev_id != 0 do return
	n.cursor_shape_dev_id = wl_alloc_id(w)
	args := [2]u32{n.cursor_shape_dev_id, n.pointer_id}
	wl_send_words(
		w,
		n.cursor_shape_mgr_id,
		WP_CURSOR_SHAPE_MGR_REQ_GET_POINTER,
		args[:],
	)
	if n.pointer_entered do apply_wayland_cursor(win)
}

@(private)
apply_wayland_cursor :: proc(win: ^Window) {
	if win.native.pointer_entered do send_wayland_cursor(win, shown_cursor(win))
}

@(private)
send_wayland_cursor :: proc(win: ^Window, cursor: headless.Cursor) {
	n := &win.native
	w := &n.wire
	if w.sock < 0 || w.errored do return
	ensure_cursor_shape_device(win)
	if n.cursor_shape_dev_id == 0 do return
	args := [2]u32{n.pointer_serial, wayland_cursor_shape(cursor)}
	wl_send_words(
		w,
		n.cursor_shape_dev_id,
		WP_CURSOR_SHAPE_DEV_REQ_SET_SHAPE,
		args[:],
	)
	wl_wire_flush(w)
}

@(private = "file")
handle_touch_event :: proc(win: ^Window, opcode: u32, payload: []u8) {
	off := 0
	switch opcode {
	case WL_TOUCH_EVT_DOWN:
		if len(payload) < 24 do return
		serial, _ := wl_read_u32(payload, &off)
		_, _ = wl_read_u32(payload, &off)
		surface, _ := wl_read_u32(payload, &off)
		if surface != win.native.surface_id || win.touch.active do return
		win.native.transfer.serial = serial
		id, _ := wl_read_u32(payload, &off)
		x, _ := wl_read_i32(payload, &off)
		y, _ := wl_read_i32(payload, &off)
		begin_touch(win, id, {f32(x)/256, f32(y)/256})
	case WL_TOUCH_EVT_MOTION:
		if len(payload) < 16 do return
		off = 4
		id, _ := wl_read_u32(payload, &off)
		x, _ := wl_read_i32(payload, &off)
		y, _ := wl_read_i32(payload, &off)
		move_touch(win, id, {f32(x)/256, f32(y)/256})
	case WL_TOUCH_EVT_UP:
		off = 8
		if id, ok := wl_read_u32(payload, &off); ok do end_touch(win, id)
	case WL_TOUCH_EVT_CANCEL:
		cancel_touch(win)
	}
}

@(private = "file")
handle_pointer_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	n := &win.native
	inp := win.input
	off := 0
	switch opcode {
	case WL_POINTER_EVT_ENTER:
		serial, ok0 := wl_read_u32(payload, &off)
		surface, ok_s := wl_read_u32(payload, &off)
		fx, ok1 := wl_read_i32(payload, &off)
		fy, ok2 := wl_read_i32(payload, &off)
		if ok0 && ok_s && surface != 0 {
			n.pointer_serial = serial
			n.pointer_entered = true
			pointer_surface(n, surface)
		}
		if inp != nil && ok1 && ok2 do place_pointer(win, fx, fy)
		apply_wayland_cursor(win)
		return
	case WL_POINTER_EVT_LEAVE:
		n.pointer_entered = false
		win.frame.edges, win.frame.held = {}, false
		if inp != nil {
			inp.mouse_inside = false
			inp.mouse_down = false
			win.needs_redraw = true
		}
		return
	}
	if inp == nil {
		return
	}
	switch opcode {
	case WL_POINTER_EVT_MOTION:
		_, _ = wl_read_u32(payload, &off) // time
		fx, ok1 := wl_read_i32(payload, &off)
		fy, ok2 := wl_read_i32(payload, &off)
		if ok1 && ok2 do place_pointer(win, fx, fy)
	case WL_POINTER_EVT_BUTTON:
		win.native.transfer.serial, _ = wl_read_u32(
			payload,
			&off,
		)                                 // serial
		ms, _ := wl_read_u32(payload, &off)
		btn, ok1 := wl_read_u32(payload, &off)
		state, ok2 := wl_read_u32(payload, &off)
		if ok1 &&
		   ok2 &&
		   btn >= EVDEV_BTN_LEFT &&
		   btn <= EVDEV_BTN_LEFT + 2 {
			if wayland_frame_button(win, Button(btn - EVDEV_BTN_LEFT), state == WL_POINTER_BUTTON_PRESSED, ms, n.transfer.serial) do return
			button_event(
				win,
				Button(btn - EVDEV_BTN_LEFT),
				state == WL_POINTER_BUTTON_PRESSED,
				inp.ctrl_down,
			)
		}
	case WL_POINTER_EVT_AXIS_SOURCE:
		source, ok := wl_read_u32(payload, &off)
		if ok do inp.direct_scroll = source == WL_POINTER_AXIS_FINGER || source == WL_POINTER_AXIS_CONTINUOUS
	case WL_POINTER_EVT_AXIS:
		_, _ = wl_read_u32(payload, &off) // time
		axis, ok1 := wl_read_u32(payload, &off)
		val, ok2 := wl_read_i32(payload, &off)
		if ok1 && ok2 && axis == WL_POINTER_AXIS_HORIZONTAL {
			scroll_event(win, {f32(val) / 256.0, 0})
		} else if ok1 &&
		   ok2 &&
		   axis == WL_POINTER_AXIS_VERTICAL {
			scroll_event(win, {0, f32(val) / 256.0})
		}
	}
}

@(private = "file")
handle_keyboard_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	n := &win.native
	off := 0

	switch opcode {
	case WL_KEYBOARD_EVT_KEYMAP:
		fd := wl_pop_fd(&n.wire)
		if fd < 0 do return
		defer linux.close(linux.Fd(fd))
		format, a := wl_read_u32(payload, &off)
		size, b := wl_read_u32(payload, &off)
		// The last keyboard left the seat. A new one will send a fresh map.
		if a && b && format == 0 {
			close_keyboard(&n.keyboard)
			return
		}
		if !a ||
		   !b ||
		   !load_keymap(
				   &n.keyboard,
				   linux.Fd(fd),
				   format,
				   size,
			   ) {
			say("wayland: could not read the seat keyboard layout", int(format), int(size))
		}
	case WL_KEYBOARD_EVT_ENTER:
		keyboard_focus(win, true)
	case WL_KEYBOARD_EVT_LEAVE:
		keyboard_focus(win, false)
		reset_compose(win)
	case WL_KEYBOARD_EVT_MODIFIERS:
		_, _ = wl_read_u32(payload, &off)
		depressed, a := wl_read_u32(payload, &off)
		latched, b := wl_read_u32(payload, &off)
		locked, c := wl_read_u32(payload, &off)
		group, d := wl_read_u32(payload, &off)
		if !a || !b || !c || !d do return
		k := &n.keyboard
		k.mods = transmute(keys.Modifiers)(depressed | latched | locked)
		k.group = int(i32(group))
		show_modifiers(win)
	case WL_KEYBOARD_EVT_KEY:
		n.transfer.serial, _ = wl_read_u32(payload, &off)
		_, _ = wl_read_u32(payload, &off)
		code, a := wl_read_u32(payload, &off)
		state, b := wl_read_u32(payload, &off)
		if a && b do press_key(win, code + 8, state == WL_KEYBOARD_KEY_STATE_PRESSED)
	}
}

// Fullscreen viewports use physical pixels. Prefer the
// output containing the main window, including at fractional scale.
_output_size :: proc(
	win: ^Window = nil,
) -> (
	width, height: int,
) {
	if win == nil do return default_output_size()
	if win.native.x11.open do return x11_output_size(win)
	for out in win.native.scaling.outputs {
		if out.width <= 0 || out.height <= 0 do continue
		if width != 0 && !out.inside do continue
		width, height = int(out.width), int(out.height)
		if out.rotated do width, height = height, width
		if out.inside do break
	}
	return
}
