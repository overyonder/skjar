package platform

import "core:os"

// DRM fourcc codes matching `VK_FORMAT_B8G8R8A8_SRGB` bytes.
DRM_FORMAT_XRGB8888 :: u32(0x34325258) // 'X','R','2','4'
DRM_FORMAT_ARGB8888 :: u32(0x34325241) // 'A','R','2','4'

DRM_FORMAT_MOD_LINEAR  :: u64(0)
DRM_FORMAT_MOD_INVALID :: u64(0x00ff_ffff_ffff_ffff)

/*
Memory layout of one DMA-BUF plane exported from Vulkan.
*/
Dmabuf_Plane :: struct {
	offset: u32, // byte offset inside exported memory
	stride: u32, // row pitch in bytes
}

/*
Returns the compositor's advertised DRM format (preferring
`DRM_FORMAT_XRGB8888`, falling back to `DRM_FORMAT_ARGB8888`)
and supported `DRM_FORMAT_MOD_*` modifiers.
*/
window_dmabuf_modifiers :: proc(
	win: ^Window,
) -> (
	drm_format: u32,
	modifiers: []u64,
) {
	return _window_dmabuf_modifiers(win)
}

/*
Returns `true` when the compositor supports explicit GPU-to-GPU
synchronization via `wp_linux_drm_syncobj_v1`.
*/
window_has_explicit_sync :: proc(win: ^Window) -> bool {
	return _window_has_explicit_sync(win)
}

/*
Imports an exported Vulkan DMA-BUF into the compositor as a
presentable buffer handle (`wl_buffer` ID). Does not close `fd`.
*/
create_dmabuf_buffer :: proc(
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
	return _create_dmabuf_buffer(
		win,
		fd,
		width,
		height,
		drm_format,
		modifier,
		planes,
	)
}

/*
Destroys a compositor buffer handle created with
`create_dmabuf_buffer`.
*/
destroy_dmabuf_buffer :: proc(win: ^Window, buf_id: u32) {
	_destroy_dmabuf_buffer(win, buf_id)
}

/*
Imports a DRM syncobj timeline fd (exported from a Vulkan
`OPAQUE_FD` timeline semaphore) into the compositor. Does not
close `fd`.
*/
import_syncobj_timeline :: proc(
	win: ^Window,
	fd: i32,
) -> (
	timeline_id: u32,
	ok: bool,
) {
	return _import_syncobj_timeline(win, fd)
}

/*
Destroys a compositor timeline handle imported via
`import_syncobj_timeline`.
*/
destroy_syncobj_timeline :: proc(
	win: ^Window,
	timeline_id: u32,
) {
	_destroy_syncobj_timeline(win, timeline_id)
}

/*
Attaches `buf_id` to the window surface, sets explicit acquire
and release syncobj points when `acquire_tl != 0` and
`release_tl != 0`, damages the surface, commits, and flushes
immediately.
*/
present_dmabuf :: proc(
	win: ^Window,
	buf_id: u32,
	width: u32,
	height: u32,
	acquire_tl: u32,
	acquire_pt: u64,
	release_tl: u32,
	release_pt: u64,
) -> bool {
	return _present_dmabuf(
		win,
		buf_id,
		width,
		height,
		acquire_tl,
		acquire_pt,
		release_tl,
		release_pt,
	)
}

/*
Returns `true` when `buf_id` has been released by the compositor
(used on the implicit-sync fallback path).
*/
buffer_is_released :: proc(win: ^Window, buf_id: u32) -> bool {
	return _buffer_is_released(win, buf_id)
}

// Move a window which has shown nothing yet to Xwayland, which presents for
// every driver. Other threads may already hold the wake event, so keep it.
use_xwayland :: proc(win: ^Window) -> bool {
	buf: [256]u8
	if win.native.x11.display != nil || os.get_env(buf[:], "DISPLAY") == "" do return false
	wake := win.native.wake_fd
	win.native.can_wake = false
	_close_window(win)
	win.native.wake_fd, win.native.can_wake = wake, true
	if connect_x11(win) != .None do return false
	watch_appearance(win)
	return open_x11(win, win.caption, win.app_id) == .None
}
