#+private
package platform

import "core:sys/linux"

// Keep all transfer descriptors in the existing display poll. The
// display, portal and wake descriptor occupy up to three other slots.
MAX_PIPES   :: 8
DISPLAY_FDS :: 3 + MAX_PIPES

Pipe_Kind :: enum {
	Paste,
	Drop,
	Send,
}
Data_Pipe :: struct {
	fd:     linux.Fd,
	kind:   Pipe_Kind,
	offer:  u32,
	source: ^Wayland_Source,
	offset: int,
	data:   [dynamic]u8,
}

nonblocking :: proc(fd: linux.Fd) -> bool {
	flags, err := linux.fcntl(fd, linux.F_GETFL)
	return(
		err == .NONE &&
		linux.fcntl(fd, linux.F_SETFL, flags + {.NONBLOCK}) ==
			.NONE \
	)
}

receive_offer :: proc(
	win: ^Window,
	id: u32,
	mime: string,
	kind: Pipe_Kind,
) -> bool {
	t := &win.native.transfer
	if id == 0 || len(t.pipes) >= MAX_PIPES do return false
	pair: [2]linux.Fd
	if linux.pipe2(&pair, {.CLOEXEC}) != .NONE do return false
	defer linux.close(pair[1])
	// Only our end may be non-blocking. The peer owns its write policy.
	words: [16]u32
	count := 0
	if !nonblocking(pair[0]) ||
	   !wl_append_string_words(words[:], &count, mime) ||
	   !wl_send_words(
			   &win.native.wire,
			   id,
			   1,
			   words[:count],
			   []i32{i32(pair[1])},
		   ) {
		linux.close(pair[0])
		return false
	}
	append(
		&t.pipes,
		Data_Pipe{fd = pair[0], kind = kind, offer = id},
	)
	return true
}

close_pipe :: proc(p: ^Data_Pipe) {
	linux.close(p.fd)
	delete(p.data)
	if p.source != nil do release_source(p.source)
}

cancel_wayland_paste :: proc(win: ^Window) {
	pipes := &win.native.transfer.pipes
	for &p, i in pipes^ {
		if p.kind == .Paste {
			close_pipe(&p)
			unordered_remove(pipes, i)
			return
		}
	}
}

prepare_pipes :: proc(
	win: ^Window,
	poll: []linux.Poll_Fd,
) -> int {
	for &p, i in win.native.transfer.pipes {
		poll[i] = {
			fd     = p.fd,
			events = {.IN},
		}
		if p.kind == .Send do poll[i].events = {.OUT}
	}
	return len(win.native.transfer.pipes)
}

// A client can close its end between poll and write. Contain SIGPIPE
// to this write without changing the application's signal policy.
write_pipe :: proc(p: ^Data_Pipe) -> (done: bool) {
	mask := bit_set[0 ..< 64;u64]{int(linux.Signal.SIGPIPE) - 1}
	block := transmute(linux.Sig_Set)mask
	old, pending: linux.Sig_Set
	if linux.rt_sigprocmask(.SIG_BLOCK, &block, &old) != .NONE do return true
	defer linux.rt_sigprocmask(.SIG_SETMASK, &old, nil)
	if linux.rt_sigpending(&pending) != .NONE do return true
	bytes := transmute([]u8)p.source.text
	count, err := linux.write(p.fd, bytes[p.offset:])
	if err == .EAGAIN || err == .EINTR do return false
	if err == .EPIPE && pending[0] & block[0] == 0 {
		wait: linux.Time_Spec
		info: linux.Sig_Info
		linux.rt_sigtimedwait(&block, &info, &wait)
	}
	if err != .NONE do return true
	p.offset += int(count)
	return p.offset == len(bytes)
}

read_pipe :: proc(p: ^Data_Pipe) -> (done, ok: bool) {
	buf: [16384]u8
	for _ in 0 ..< 16 {
		n, err := linux.read(p.fd, buf[:])
		if err == .EAGAIN || err == .EINTR do return false, false
		if err != .NONE || int(n) > MAX_TRANSFER - len(p.data) do return true, false
		if n == 0 do return true, true
		append(&p.data, ..buf[:n])
	}
	return false, false
}

service_pipes :: proc(win: ^Window, poll: []linux.Poll_Fd) {
	t, w := &win.native.transfer, &win.native.wire
	for i := len(t.pipes) - 1; i >= 0; i -= 1 {
		if poll[i].revents == {} do continue
		p := &t.pipes[i]
		if p.kind == .Send {
			if !write_pipe(p) do continue
		} else {
			done, ok := read_pipe(p)
			if !done do continue
			value := string(p.data[:]) if ok else ""
			if p.kind == .Paste {
				finish_paste(win, value)
			} else {
				if drop_uris(win, value) && t.version >= 3 do wl_send_words(w, p.offer, 3, nil)
				offer_destroy(w, p.offer)
			}
		}
		close_pipe(p)
		unordered_remove(&t.pipes, i)
	}
}
