#+private
package platform

import "core:sys/linux"

// Make `len(ids)` buffers of ordinary memory, one after another in `pixels`.
_create_shared_buffers :: proc(win: ^Window, width, height: u32, ids: []u32) -> (pixels: []u8, ok: bool) {
	n := &win.native
	PAGE :: 4096
	one := int(width) * int(height) * 4
	size := (one * len(ids) + PAGE - 1) &~ (PAGE - 1)
	if one <= 0 || size <= 0 || size > int(max(i32)) do return
	if n.x11.open {
		if !n.x11.wire.true_color do return
		fd, problem := linux.memfd_create("window", {.CLOEXEC})
		if problem != .NONE do return
		defer linux.close(fd)
		if linux.ftruncate(fd, i64(size)) != .NONE do return
		address, issue := linux.mmap(0, uint(size), {.READ, .WRITE}, {.SHARED}, fd)
		if issue != .NONE do return
		pixels = ([^]u8)(address)[:size]
		n.x11.shared = pixels
		for &id, i in ids do id = u32(i + 1)
		return pixels, true
	}
	w, m := &n.wire, &n.marquee
	if m.shm_name == 0 do return
	if m.shm == 0 {
		m.shm = wl_alloc_id(w)
		if !wl_send_bind(w, n.registry_id, m.shm_name, "wl_shm", 1, m.shm) do return
	}
	fd, problem := linux.memfd_create("window", {.CLOEXEC})
	if problem != .NONE do return
	defer linux.close(fd)
	if linux.ftruncate(fd, i64(size)) != .NONE do return
	address, issue := linux.mmap(0, uint(size), {.READ, .WRITE}, {.SHARED}, fd)
	if issue != .NONE do return
	pixels = ([^]u8)(address)[:size]
	defer if !ok {
		linux.munmap(address, uint(size))
		pixels = nil
	}
	XRGB8888 :: 1
	pool := wl_alloc_id(w)
	if !wl_send_words(w, m.shm, 0, {pool, u32(size)}, {i32(fd)}) do return
	for &id, i in ids {
		id = wl_alloc_id(w)
		if !wl_send_words(w, pool, 0, {id, u32(i * one), width, height, width * 4, XRGB8888}) do return
		track_buffer(n, id)
	}
	ok = wl_send_words(w, pool, 1, nil) && wl_wire_flush(w)
	return
}

_destroy_shared_buffers :: proc(win: ^Window, pixels: []u8, ids: []u32) {
	if win.native.x11.open {
		win.native.x11.shared = nil
		if pixels != nil do linux.munmap(raw_data(pixels), len(pixels))
		return
	}
	for id in ids do _destroy_dmabuf_buffer(win, id)
	if pixels != nil do linux.munmap(raw_data(pixels), len(pixels))
}
