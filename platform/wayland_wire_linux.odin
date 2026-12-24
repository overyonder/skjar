#+build linux
#+private
/*
Pure-syscall Linux `AF_UNIX` Wayland wire protocol transport.

Speaks the Wayland binary wire format directly over `socket`,
`connect`, `sendmsg`, `recvmsg` (`SCM_RIGHTS`), and `poll` with
zero `libwayland-client` or `libffi` dependencies.
*/
package platform

import "core:fmt"
import "core:mem"
import "core:sys/linux"

// ==============================================================
// Wayland object IDs, protocol opcodes, and Linux CMSG ABI
// ==============================================================

WL_DISPLAY_ID :: u32(1)

// --- wl_display -----------------------------------------------

WL_DISPLAY_REQ_SYNC         :: u32(0)
WL_DISPLAY_REQ_GET_REGISTRY :: u32(1)
WL_DISPLAY_EVT_ERROR        :: u32(0)
WL_DISPLAY_EVT_DELETE_ID    :: u32(1)

// --- wl_callback ----------------------------------------------

WL_CALLBACK_EVT_DONE :: u32(0)

// --- wl_registry ----------------------------------------------

WL_REGISTRY_REQ_BIND          :: u32(0)
WL_REGISTRY_EVT_GLOBAL        :: u32(0)
WL_REGISTRY_EVT_GLOBAL_REMOVE :: u32(1)

// --- wl_compositor, wl_surface, wl_buffer ---------------------

WL_COMPOSITOR_REQ_CREATE_SURFACE :: u32(0)
WL_COMPOSITOR_REQ_CREATE_REGION  :: u32(1)

WL_SURFACE_REQ_DESTROY          :: u32(0)
WL_SURFACE_REQ_ATTACH           :: u32(1)
WL_SURFACE_REQ_DAMAGE           :: u32(2)
WL_SURFACE_REQ_FRAME            :: u32(3)
WL_SURFACE_REQ_SET_INPUT_REGION :: u32(5)
WL_SURFACE_REQ_COMMIT           :: u32(6)
WL_SURFACE_REQ_SET_BUFFER_SCALE :: u32(8)
WL_SURFACE_REQ_DAMAGE_BUFFER    :: u32(9)

WL_SURFACE_EVT_ENTER                  :: u32(0)
WL_SURFACE_EVT_LEAVE                  :: u32(1)
WL_SURFACE_EVT_PREFERRED_BUFFER_SCALE :: u32(2)

WL_BUFFER_REQ_DESTROY :: u32(0)
WL_BUFFER_EVT_RELEASE :: u32(0)

// --- Output scale, fractional-scale-v1 and viewporter ----------

WL_OUTPUT_EVT_GEOMETRY          :: u32(0)
WL_OUTPUT_EVT_MODE              :: u32(1)
WL_OUTPUT_EVT_SCALE             :: u32(3)
WL_OUTPUT_EVT_NAME              :: u32(4)
WL_OUTPUT_REQ_RELEASE           :: u32(0)
WP_SCALE_MGR_REQ_DESTROY        :: u32(0)
WP_SCALE_MGR_REQ_GET_SCALE      :: u32(1)
WP_SCALE_REQ_DESTROY            :: u32(0)
WP_SCALE_EVT_PREFERRED_SCALE    :: u32(0)
WP_VIEWPORTER_REQ_DESTROY       :: u32(0)
WP_VIEWPORTER_REQ_GET_VIEWPORT  :: u32(1)
WP_VIEWPORT_REQ_DESTROY         :: u32(0)
WP_VIEWPORT_REQ_SET_DESTINATION :: u32(2)

// --- wl_seat, wl_pointer, wl_keyboard -------------------------

WL_SEAT_REQ_GET_POINTER     :: u32(0)
WL_SEAT_REQ_GET_KEYBOARD    :: u32(1)
WL_SEAT_REQ_RELEASE         :: u32(3)
WL_SEAT_EVT_CAPABILITIES    :: u32(0)
WL_SEAT_CAPABILITY_POINTER  :: u32(1)
WL_SEAT_CAPABILITY_KEYBOARD :: u32(2)

WL_POINTER_REQ_RELEASE     :: u32(1)
WL_POINTER_EVT_ENTER       :: u32(0)
WL_POINTER_EVT_LEAVE       :: u32(1)
WL_POINTER_EVT_MOTION      :: u32(2)
WL_POINTER_EVT_BUTTON      :: u32(3)
WL_POINTER_EVT_AXIS        :: u32(4)
WL_POINTER_EVT_AXIS_SOURCE :: u32(6)
WL_POINTER_AXIS_FINGER     :: u32(1)
WL_POINTER_AXIS_CONTINUOUS :: u32(2)
WL_POINTER_BUTTON_PRESSED  :: u32(1)
WL_POINTER_AXIS_VERTICAL   :: u32(0)
WL_POINTER_AXIS_HORIZONTAL :: u32(1)
EVDEV_BTN_LEFT             :: u32(0x110)
EVDEV_BTN_RIGHT            :: u32(0x111)

WL_KEYBOARD_REQ_RELEASE       :: u32(0)
WL_KEYBOARD_EVT_KEYMAP        :: u32(0)
WL_KEYBOARD_EVT_ENTER         :: u32(1)
WL_KEYBOARD_EVT_LEAVE         :: u32(2)
WL_KEYBOARD_EVT_KEY           :: u32(3)
WL_KEYBOARD_EVT_MODIFIERS     :: u32(4)
WL_KEYBOARD_KEY_STATE_PRESSED :: u32(1)

// --- cursor-shape-v1 ------------------------------------------

WP_CURSOR_SHAPE_MGR_REQ_DESTROY     :: u32(0)
WP_CURSOR_SHAPE_MGR_REQ_GET_POINTER :: u32(1)
WP_CURSOR_SHAPE_DEV_REQ_DESTROY     :: u32(0)
WP_CURSOR_SHAPE_DEV_REQ_SET_SHAPE   :: u32(1)

WP_CURSOR_SHAPE_DEFAULT     :: u32(1)
WP_CURSOR_SHAPE_POINTER     :: u32(4)
WP_CURSOR_SHAPE_TEXT        :: u32(9)
WP_CURSOR_SHAPE_MOVE        :: u32(13)
WP_CURSOR_SHAPE_NOT_ALLOWED :: u32(15)
WP_CURSOR_SHAPE_GRAB        :: u32(16)
WP_CURSOR_SHAPE_GRABBING    :: u32(17)
WP_CURSOR_SHAPE_EW_RESIZE   :: u32(26)
WP_CURSOR_SHAPE_NS_RESIZE   :: u32(27)
WP_CURSOR_SHAPE_NESW_RESIZE :: u32(28)
WP_CURSOR_SHAPE_NWSE_RESIZE :: u32(29)

// --- xdg-shell and xdg-decoration-unstable-v1 -----------------

XDG_WM_BASE_REQ_DESTROY         :: u32(0)
XDG_WM_BASE_REQ_GET_XDG_SURFACE :: u32(2)
XDG_WM_BASE_REQ_PONG            :: u32(3)
XDG_WM_BASE_EVT_PING            :: u32(0)

XDG_SURFACE_REQ_DESTROY       :: u32(0)
XDG_SURFACE_REQ_GET_TOPLEVEL  :: u32(1)
XDG_SURFACE_REQ_ACK_CONFIGURE :: u32(4)
XDG_SURFACE_EVT_CONFIGURE     :: u32(0)

XDG_TOPLEVEL_REQ_DESTROY          :: u32(0)
XDG_TOPLEVEL_REQ_SET_TITLE        :: u32(2)
XDG_TOPLEVEL_REQ_SET_APPID        :: u32(3)
XDG_TOPLEVEL_REQ_SET_MAX_SIZE     :: u32(7)
XDG_TOPLEVEL_REQ_SET_MIN_SIZE     :: u32(8)
XDG_TOPLEVEL_REQ_SET_FULLSCREEN   :: u32(11)
XDG_TOPLEVEL_REQ_UNSET_FULLSCREEN :: u32(12)
XDG_TOPLEVEL_EVT_CONFIGURE        :: u32(0)
XDG_TOPLEVEL_EVT_CLOSE            :: u32(1)

ZXDG_DECO_MGR_REQ_DESTROY        :: u32(0)
ZXDG_DECO_MGR_REQ_GET_DECORATION :: u32(1)
ZXDG_DECO_REQ_DESTROY            :: u32(0)
ZXDG_DECO_REQ_SET_MODE           :: u32(1)
ZXDG_DECO_MODE_SERVER            :: u32(2)

// --- zwp_linux_dmabuf_v1 --------------------------------------

ZWP_DMABUF_REQ_DESTROY              :: u32(0)
ZWP_DMABUF_REQ_CREATE_PARAMS        :: u32(1)
ZWP_DMABUF_REQ_GET_SURFACE_FEEDBACK :: u32(3)
ZWP_DMABUF_EVT_MODIFIER             :: u32(1)

ZWP_PARAMS_REQ_DESTROY      :: u32(0)
ZWP_PARAMS_REQ_ADD          :: u32(1)
ZWP_PARAMS_REQ_CREATE_IMMED :: u32(3)

ZWP_FEEDBACK_REQ_DESTROY         :: u32(0)
ZWP_FEEDBACK_EVT_DONE            :: u32(0)
ZWP_FEEDBACK_EVT_FORMAT_TABLE    :: u32(1)
ZWP_FEEDBACK_EVT_TRANCHE_FORMATS :: u32(5)

// --- wp_linux_drm_syncobj_v1 ----------------------------------

WP_SYNCOBJ_MGR_REQ_DESTROY         :: u32(0)
WP_SYNCOBJ_MGR_REQ_GET_SURFACE     :: u32(1)
WP_SYNCOBJ_MGR_REQ_IMPORT_TIMELINE :: u32(2)

WP_SYNCOBJ_TIMELINE_REQ_DESTROY :: u32(0)

WP_SYNCOBJ_SURF_REQ_DESTROY     :: u32(0)
WP_SYNCOBJ_SURF_REQ_SET_ACQUIRE :: u32(1)
WP_SYNCOBJ_SURF_REQ_SET_RELEASE :: u32(2)

// --- Linux SCM_RIGHTS control-message header (x86-64 ABI) -----

SOL_SOCKET :: i32(1)
SCM_RIGHTS :: i32(1)

Cmsg_Hdr :: struct {
	len:   uint, // byte length including header
	level: i32,  // SOL_SOCKET
	type:  i32,  // SCM_RIGHTS
}
#assert(size_of(Cmsg_Hdr) == 16)

// Packed 16-byte entry inside `dmabuf_feedback.format_table`.
Dmabuf_Format_Entry :: struct {
	format:   u32,
	_pad:     u32,
	modifier: u64,
}
#assert(size_of(Dmabuf_Format_Entry) == 16)

// ==============================================================
// Wire transport buffers and socket primitives
// ==============================================================

WL_OUT_BUF_CAP :: 65536
WL_IN_BUF_CAP  :: 65536
WL_OUT_FD_CAP  :: 28
WL_IN_FD_CAP   :: 64

Wl_Wire :: struct {
	out_buf:      [WL_OUT_BUF_CAP]u8,
	in_buf:       [WL_IN_BUF_CAP]u8,
	out_fds:      [WL_OUT_FD_CAP]i32,
	in_fds:       [WL_IN_FD_CAP]i32,
	out_len:      int,
	out_fd_count: int,
	in_len:       int,
	in_fd_head:   int,
	in_fd_count:  int,
	sock:         linux.Fd,
	next_id:      u32,
	free_ids:     [dynamic; 32]u32, // Only after wl_display.delete_id
	errored:      bool,
}

wl_wire_connect :: proc(
	w: ^Wl_Wire,
	socket_path: string,
) -> bool {
	w^ = Wl_Wire {
		sock    = linux.Fd(-1),
		next_id = 2, // 1 is reserved for wl_display
	}
	if len(socket_path) == 0 || len(socket_path) >= 108 {
		return false
	}

	fd, serr := linux.socket(
		.UNIX,
		.STREAM,
		{.CLOEXEC},
		linux.Protocol(0),
	)
	if serr != .NONE {
		return false
	}

	addr: linux.Sock_Addr_Un
	addr.sun_family = .UNIX
	copy(addr.sun_path[:], socket_path)
	addr.sun_path[len(socket_path)] = 0

	if cerr := linux.connect(fd, &addr); cerr != .NONE {
		linux.close(fd)
		return false
	}

	w.sock = fd
	return true
}

wl_wire_close :: proc(w: ^Wl_Wire) {
	for w.in_fd_count > 0 {
		fd := wl_pop_fd(w)
		if fd >= 0 {
			linux.close(linux.Fd(fd))
		}
	}
	if w.sock >= 0 {
		linux.close(w.sock)
		w.sock = linux.Fd(-1)
	}
}

wl_alloc_id :: proc(w: ^Wl_Wire) -> u32 {
	if len(w.free_ids) > 0 do return pop(&w.free_ids)
	id := w.next_id
	w.next_id += 1
	return id
}

wl_pop_fd :: proc(w: ^Wl_Wire) -> i32 {
	if w.in_fd_count <= 0 {
		return -1
	}
	fd := w.in_fds[w.in_fd_head]
	w.in_fd_head = (w.in_fd_head + 1) % WL_IN_FD_CAP
	w.in_fd_count -= 1
	return fd
}

@(private = "file")
wl_push_in_fd :: proc(w: ^Wl_Wire, fd: i32) {
	if w.in_fd_count >= WL_IN_FD_CAP {
		linux.close(linux.Fd(fd))
		return
	}
	tail := (w.in_fd_head + w.in_fd_count) % WL_IN_FD_CAP
	w.in_fds[tail] = fd
	w.in_fd_count += 1
}

/*
Flushes all queued outgoing Wayland messages (and any attached
`SCM_RIGHTS` file descriptors) to the compositor Unix socket.
Does not close caller-owned fds in `w.out_fds`.
*/
wl_wire_flush :: proc(w: ^Wl_Wire) -> bool {
	if w.sock < 0 || w.errored {
		return false
	}
	if w.out_len == 0 && w.out_fd_count == 0 {
		return true
	}

	sent := 0
	fds_sent := false
	cmsg_buf: [256]u8

	for sent < w.out_len {
		iov := [1]linux.IO_Vec {
			{
				base = raw_data(w.out_buf[sent:w.out_len]),
				len = uint(w.out_len - sent),
			},
		}
		msg := linux.Msg_Hdr {
			iov = iov[:],
		}

		if !fds_sent && w.out_fd_count > 0 {
			data_len := uint(w.out_fd_count * size_of(i32))
			cmsg_len := size_of(Cmsg_Hdr) + data_len
			cmsg_space := (cmsg_len + 7) & ~uint(7)
			mem.zero(&cmsg_buf[0], int(cmsg_space))
			hdr := cast(^Cmsg_Hdr)&cmsg_buf[0]
			hdr.len = cmsg_len
			hdr.level = SOL_SOCKET
			hdr.type = SCM_RIGHTS
			mem.copy(
				&cmsg_buf[size_of(Cmsg_Hdr)],
				&w.out_fds[0],
				int(data_len),
			)
			msg.control = cmsg_buf[:cmsg_space]
		}

		n, err := linux.sendmsg(w.sock, &msg, {.NOSIGNAL})
		if err == .EINTR {
			continue
		}
		if err == .EAGAIN {
			pfd := [1]linux.Poll_Fd {
				{fd = w.sock, events = {.OUT}},
			}
			_, perr := linux.poll(pfd[:], -1)
			if perr != .NONE && perr != .EINTR {
				w.errored = true
				return false
			}
			continue
		}
		if err != .NONE || n <= 0 {
			w.errored = true
			return false
		}
		sent += n
		fds_sent = true
	}

	w.out_len = 0
	w.out_fd_count = 0
	return true
}

/*
Reads one batch of bytes and attached `SCM_RIGHTS` fds from the
Wayland socket into `w.in_buf` / `w.in_fds`. Returns `got_data`
true when bytes were read (`false` on nonblocking `EAGAIN`).
*/
wl_wire_recv :: proc(
	w: ^Wl_Wire,
	nonblock: bool,
) -> (
	got_data: bool,
	ok: bool,
) {
	if w.sock < 0 || w.errored {
		return false, false
	}
	space := WL_IN_BUF_CAP - w.in_len
	if space <= 0 {
		fmt.eprintln("wayland: incoming wire buffer full")
		w.errored = true
		return false, false
	}

	iov := [1]linux.IO_Vec {
		{
			base = raw_data(w.in_buf[w.in_len:]),
			len = uint(space),
		},
	}
	cmsg_buf: [512]u8
	msg := linux.Msg_Hdr {
		iov     = iov[:],
		control = cmsg_buf[:],
	}

	flags := linux.Socket_Msg{.CMSG_CLOEXEC}
	if nonblock {
		flags += {.DONTWAIT}
	}

	for {
		n, err := linux.recvmsg(w.sock, &msg, flags)
		if err == .EINTR {
			continue
		}
		if err == .EAGAIN && nonblock {
			return false, true
		}
		if err != .NONE || n <= 0 {
			w.errored = true
			return false, false
		}
		w.in_len += n

		// Extract every SCM_RIGHTS fd in wire arrival order.
		ctrl_len := uint(len(msg.control))
		off := uint(0)
		for off + size_of(Cmsg_Hdr) <= ctrl_len {
			hdr := cast(^Cmsg_Hdr)&msg.control[off]
			if hdr.len < size_of(Cmsg_Hdr) ||
			   off + hdr.len > ctrl_len {
				break
			}
			if hdr.level == SOL_SOCKET &&
			   hdr.type == SCM_RIGHTS {
				fd_bytes := hdr.len - size_of(Cmsg_Hdr)
				count := fd_bytes / size_of(i32)
				for i in 0 ..< count {
					p :=
						off +
						size_of(Cmsg_Hdr) +
						i * size_of(i32)
					fd := (cast(^i32)&msg.control[p])^
					wl_push_in_fd(w, fd)
				}
			}
			off += (hdr.len + 7) & ~uint(7)
		}
		return true, true
	}
}

// ==============================================================
// Outgoing message encoding helpers
// ==============================================================

wl_send_words :: proc(
	w: ^Wl_Wire,
	obj_id: u32,
	opcode: u32,
	words: []u32,
	fds: []i32 = nil,
) -> bool {
	msg_bytes := 8 + len(words) * 4
	if w.out_len + msg_bytes > WL_OUT_BUF_CAP ||
	   w.out_fd_count + len(fds) > WL_OUT_FD_CAP {
		if !wl_wire_flush(w) {
			return false
		}
	}

	p := w.out_len
	(cast(^u32)&w.out_buf[p])^ = obj_id
	(cast(^u32)&w.out_buf[p + 4])^ =
		(u32(msg_bytes) << 16) | (opcode & 0xffff)
	if len(words) > 0 {
		mem.copy(
			&w.out_buf[p + 8],
			raw_data(words),
			len(words) * 4,
		)
	}
	w.out_len += msg_bytes

	if len(fds) > 0 {
		for fd in fds {
			w.out_fds[w.out_fd_count] = fd
			w.out_fd_count += 1
		}
		// Flush immediately when sending fds so the kernel copies
		// them out of caller ownership before returning.
		return wl_wire_flush(w)
	}
	return true
}

wl_append_string_words :: proc(
	buf: []u32,
	count: ^int,
	s: string,
) -> bool {
	slen := len(s) + 1 // includes NUL terminator
	pad_words := (slen + 3) / 4
	if count^ + 1 + pad_words > len(buf) {
		return false
	}
	buf[count^] = u32(slen)
	count^ += 1
	for i in 0 ..< pad_words {
		buf[count^ + i] = 0
	}
	dst := cast([^]u8)&buf[count^]
	if len(s) > 0 {
		mem.copy(dst, raw_data(s), len(s))
	}
	dst[len(s)] = 0
	count^ += pad_words
	return true
}

wl_send_bind :: proc(
	w: ^Wl_Wire,
	reg_id: u32,
	name: u32,
	iface_name: string,
	version: u32,
	new_id: u32,
) -> bool {
	words: [64]u32
	n := 0
	words[n] = name
	n += 1
	if !wl_append_string_words(words[:], &n, iface_name) {
		return false
	}
	words[n] = version
	n += 1
	words[n] = new_id
	n += 1
	return wl_send_words(
		w,
		reg_id,
		WL_REGISTRY_REQ_BIND,
		words[:n],
	)
}

wl_send_string :: proc(
	w: ^Wl_Wire,
	obj_id: u32,
	opcode: u32,
	s: string,
) -> bool {
	words: [128]u32
	n := 0
	if !wl_append_string_words(words[:], &n, s) {
		return false
	}
	return wl_send_words(w, obj_id, opcode, words[:n])
}

// ==============================================================
// Incoming payload decoding helpers
// ==============================================================

wl_read_u32 :: proc(
	payload: []u8,
	off: ^int,
) -> (
	val: u32,
	ok: bool,
) {
	if off^ + 4 > len(payload) {
		return 0, false
	}
	val = (cast(^u32)&payload[off^])^
	off^ += 4
	return val, true
}

wl_read_i32 :: proc(
	payload: []u8,
	off: ^int,
) -> (
	val: i32,
	ok: bool,
) {
	u, uok := wl_read_u32(payload, off)
	return i32(u), uok
}

wl_read_string :: proc(
	payload: []u8,
	off: ^int,
) -> (
	s: string,
	ok: bool,
) {
	slen, sok := wl_read_u32(payload, off)
	if !sok {
		return "", false
	}
	if slen == 0 {
		return "", true
	}
	padded := int((slen + 3) & ~u32(3))
	if off^ + padded > len(payload) {
		return "", false
	}
	raw := payload[off^:off^ + int(slen)]
	off^ += padded
	if len(raw) > 0 && raw[len(raw) - 1] == 0 {
		raw = raw[:len(raw) - 1]
	}
	return string(raw), true
}

wl_read_array :: proc(
	payload: []u8,
	off: ^int,
) -> (
	data: []u8,
	ok: bool,
) {
	alen, aok := wl_read_u32(payload, off)
	if !aok {
		return nil, false
	}
	padded := int((alen + 3) & ~u32(3))
	if off^ + padded > len(payload) {
		return nil, false
	}
	data = payload[off^:off^ + int(alen)]
	off^ += padded
	return data, true
}
