package gpu

import "../platform"
import "core:c"
import "core:dynlib"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:time"
import vk "vendor:vulkan"

RING_BUFFERS :: 3

// `vendor:vulkan` defines `QUEUE_FAMILY_FOREIGN_EXT :: 2`
// instead of C's `(~2U)`, so define the spec constant directly.
@(private)
QUEUE_FAMILY_FOREIGN :: ~u32(2)

@(private = "file")
DMA_BUF_SYNC_WRITE :: u32(2)

// `_IOW('b', 3, struct dma_buf_import_sync_file)` on Linux ABI.
@(private = "file")
DMA_BUF_IOCTL_IMPORT_SYNC_FILE :: u32(0x4008_6203)

@(private = "file")
Dma_Buf_Import_Sync_File :: struct {
	flags: u32,
	fd:    i32,
}
#assert(size_of(Dma_Buf_Import_Sync_File) == 8)

// Linux `<drm/drm.h>` syncobj UAPI constants and structs.
@(private = "file")
DRM_SYNCOBJ_FD_TO_HANDLE_IMPORT_SYNC_FILE :: u32(1 << 0)

@(private = "file")
DRM_SYNCOBJ_WAIT_ALL :: u32(1 << 0)
@(private = "file")
DRM_SYNCOBJ_WAIT_FOR_SUBMIT :: u32(1 << 1)

@(private = "file")
DRM_IOCTL_SYNCOBJ_CREATE :: u32(0xC008_64BF)
@(private = "file")
DRM_IOCTL_SYNCOBJ_DESTROY :: u32(0xC008_64C0)
@(private = "file")
DRM_IOCTL_SYNCOBJ_HANDLE_TO_FD :: u32(0xC010_64C1)
@(private = "file")
DRM_IOCTL_SYNCOBJ_FD_TO_HANDLE :: u32(0xC010_64C2)
@(private = "file")
DRM_IOCTL_SYNCOBJ_TIMELINE_WAIT :: u32(0xC028_64CA)
@(private = "file")
DRM_IOCTL_SYNCOBJ_QUERY :: u32(0xC018_64CB)
@(private = "file")
DRM_IOCTL_SYNCOBJ_TRANSFER :: u32(0xC020_64CC)
@(private = "file")
DRM_IOCTL_SYNCOBJ_TIMELINE_SIGNAL :: u32(0xC018_64CD)

@(private = "file")
Drm_Syncobj_Create :: struct {
	handle: u32,
	flags:  u32,
}
#assert(size_of(Drm_Syncobj_Create) == 8)

@(private = "file")
Drm_Syncobj_Destroy :: struct {
	handle: u32,
	pad:    u32,
}
#assert(size_of(Drm_Syncobj_Destroy) == 8)

@(private = "file")
Drm_Syncobj_Handle :: struct {
	handle: u32,
	flags:  u32,
	fd:     i32,
	pad:    u32,
}
#assert(size_of(Drm_Syncobj_Handle) == 16)

@(private = "file")
Drm_Syncobj_Transfer :: struct {
	src_handle: u32,
	dst_handle: u32,
	src_point:  u64,
	dst_point:  u64,
	flags:      u32,
	pad:        u32,
}
#assert(size_of(Drm_Syncobj_Transfer) == 32)

@(private = "file")
Drm_Syncobj_Timeline_Wait :: struct {
	handles:        u64,
	points:         u64,
	timeout_nsec:   i64,
	count_handles:  u32,
	flags:          u32,
	first_signaled: u32,
	pad:            u32,
}
#assert(size_of(Drm_Syncobj_Timeline_Wait) == 40)

@(private = "file")
Drm_Syncobj_Timeline_Array :: struct {
	handles:       u64,
	points:        u64,
	count_handles: u32,
	flags:         u32,
}
#assert(size_of(Drm_Syncobj_Timeline_Array) == 24)

@(private)
Present_Slot :: struct {
	image:          vk.Image,
	memory:         vk.DeviceMemory,
	view:           vk.ImageView,
	sync_sem:       vk.Semaphore, // exportable SYNC_FD binary sem
	acquire_point:  u64,
	release_point:  u64,
	acquire_handle: u32, // DRM syncobj handle (GPU -> compositor)
	release_handle: u32, // DRM syncobj handle (compositor -> GPU)
	wl_buffer_id:   u32,
	wl_acquire_tl:  u32,
	wl_release_tl:  u32,
	dmabuf_fd:      i32, // open only on implicit-sync fallback
}

@(private)
Present_State :: struct {
	using wsi:            Swapchain_State,
	chosen_modifier:      u64,
	buffers:              [RING_BUFFERS]Present_Slot,
	drm_fd:               linux.Fd,
	drm_transfer_handle:  u32,
	drm_format:           u32,
	chosen_planes:        u32,
	foreign_queue_family: u32,
	ring_cursor:          u32,
	has_foreign_queue:    bool,
	shared:               Shared_State,
	xcb:                  Xcb_State,
}

@(private)
reset_present :: proc(r: ^Renderer) {
	r.drm_fd = -1
	for &slot in r.buffers {
		slot.dmabuf_fd = -1
	}
}

// Windows looks there by itself.
@(private)
beside_program :: proc(library: string) -> string {
	folder, _ := os.get_executable_directory(context.temp_allocator)
	return strings.concatenate({folder, "/", library}, context.temp_allocator)
}

@(private)
init_surface :: proc(r: ^Renderer) -> bool {
	if r.win.native.x11.open do return init_xcb_surface(r)
	r.slots = r.buffers[:]
	if platform.window_has_explicit_sync(r.win) do init_drm_syncobj_node(r)
	return true
}

/*
On X11 the driver shows the pictures, through its own copy of libxcb. That's
in memory already, because every driver for X11 needs it. It gets a connection
of its own, which only has to know the window's number.
*/
@(private)
Xcb_State :: struct {
	lib:        dynlib.Library,
	connection: rawptr,
	disconnect: proc "c" (connection: rawptr),
}

@(private = "file")
init_xcb_surface :: proc(r: ^Renderer) -> bool {
	lib, loaded := dynlib.load_library("libxcb.so.1")
	if !loaded || r.fn.CreateXcbSurfaceKHR == nil {
		if loaded do dynlib.unload_library(lib)
		// Draw into ordinary memory and send rows over Skjar's own X11 socket.
		r.slots = r.buffers[:]
		return true
	}
	r.xcb.lib = lib
	connect := cast(proc "c" (name: cstring, screen: rawptr) -> rawptr)dynlib.symbol_address(lib, "xcb_connect") or_return
	broken := cast(proc "c" (connection: rawptr) -> i32)dynlib.symbol_address(lib, "xcb_connection_has_error") or_return
	r.xcb.disconnect = cast(proc "c" (connection: rawptr))dynlib.symbol_address(lib, "xcb_disconnect") or_return
	r.xcb.connection = connect(nil, nil)
	if broken(r.xcb.connection) != 0 {
		platform.say("The graphics driver cannot connect to the X server.")
		return false
	}
	if r.fn.CreateXcbSurfaceKHR == nil do return false
	info := vk.XcbSurfaceCreateInfoKHR {
		sType      = .XCB_SURFACE_CREATE_INFO_KHR,
		connection = cast(^vk.xcb_connection_t)r.xcb.connection,
		window     = vk.xcb_window_t(r.win.native.x11.window),
	}
	res := r.fn.CreateXcbSurfaceKHR(r.instance, &info, nil, &r.surface)
	if res != .SUCCESS do failed("CreateXcbSurfaceKHR", res)
	return res == .SUCCESS
}

// After the surface, which still uses it
@(private)
close_xcb :: proc(r: ^Renderer) {
	if r.xcb.connection != nil do r.xcb.disconnect(r.xcb.connection)
	if r.xcb.lib != nil do dynlib.unload_library(r.xcb.lib)
	r.xcb = {}
}
@(private)
close_drm :: proc(r: ^Renderer) {
	if r.drm_fd >= 0 {
		if r.drm_transfer_handle != 0 {
			drm_syncobj_destroy(r.drm_fd, r.drm_transfer_handle)
		}
		linux.close(r.drm_fd)
	}
}

@(private)
present_dmabuf :: proc(
	r: ^Renderer,
	index: u32,
) -> Frame_Status {
	slot := &r.slots[index]
	fd_info := vk.SemaphoreGetFdInfoKHR {
		sType      = .SEMAPHORE_GET_FD_INFO_KHR,
		semaphore  = slot.sync_sem,
		handleType = {.SYNC_FD},
	}
	sync_fd: c.int = -1
	if res := r.fn.GetSemaphoreFdKHR(
		r.device,
		&fd_info,
		&sync_fd,
	); res != .SUCCESS {
		failed("GetSemaphoreFdKHR (SYNC_FD)", res)
		return .Error
	}
	defer if sync_fd >= 0 {
		linux.close(linux.Fd(sync_fd))
	}
	step(r, .Export)

	if r.explicit_sync {
		next_acq := slot.acquire_point + 1
		next_rel := slot.release_point + 1
		if !signal_drm_acquire_point(
			r,
			slot.acquire_handle,
			next_acq,
			i32(sync_fd),
		) {
			return .Error
		}
		step(r, .Import)
		if !platform.present_dmabuf(
			r.win,
			slot.wl_buffer_id,
			r.extent.width,
			r.extent.height,
			slot.wl_acquire_tl,
			next_acq,
			slot.wl_release_tl,
			next_rel,
		) {
			return .Error
		}
		slot.acquire_point = next_acq
		slot.release_point = next_rel
	} else {
		if sync_fd >= 0 {
			arg := Dma_Buf_Import_Sync_File {
				flags = DMA_BUF_SYNC_WRITE,
				fd    = i32(sync_fd),
			}
			_ = linux.ioctl(
				linux.Fd(slot.dmabuf_fd),
				DMA_BUF_IOCTL_IMPORT_SYNC_FILE,
				uintptr(&arg),
			)
		}
		if !platform.present_dmabuf(
			r.win,
			slot.wl_buffer_id,
			r.extent.width,
			r.extent.height,
			0,
			0,
			0,
			0,
		) {
			return .Error
		}
	}
	return .Presented
}

@(private)
check_dmabuf_extensions :: proc(
	r: ^Renderer,
	dev: vk.PhysicalDevice,
) -> (
	ok: bool,
	has_foreign: bool,
) {
	count: u32
	if r.fn.EnumerateDeviceExtensionProperties(
		   dev,
		   nil,
		   &count,
		   nil,
	   ) !=
		   .SUCCESS ||
	   count == 0 {
		return false, false
	}
	exts := make([]vk.ExtensionProperties, count, context.temp_allocator)
	if r.fn.EnumerateDeviceExtensionProperties(
		   dev,
		   nil,
		   &count,
		   raw_data(exts),
	   ) !=
	   .SUCCESS {
		return false, false
	}

	has_mem_fd := false
	has_dmabuf := false
	has_drm_mod := false
	has_sem_fd := false

	for &e in exts {
		name := cstr_buf_to_string(e.extensionName[:])
		switch name {
		case string(vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME):
			has_mem_fd = true
		case string(
			     vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
		     ):
			has_dmabuf = true
		case string(
			     vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME,
		     ):
			has_drm_mod = true
		case string(
			     vk.KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME,
		     ):
			has_sem_fd = true
		case string(vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME):
			has_foreign = true
		}
	}
	if !has_mem_fd ||
	   !has_dmabuf ||
	   !has_drm_mod ||
	   !has_sem_fd {
		return false, false
	}
	sem_info := vk.PhysicalDeviceExternalSemaphoreInfo {
		sType      = .PHYSICAL_DEVICE_EXTERNAL_SEMAPHORE_INFO,
		handleType = {.SYNC_FD},
	}
	sem_props := vk.ExternalSemaphoreProperties {
		sType = .EXTERNAL_SEMAPHORE_PROPERTIES,
	}
	r.fn.GetPhysicalDeviceExternalSemaphoreProperties(
		dev,
		&sem_info,
		&sem_props,
	)
	return .EXPORTABLE in sem_props.externalSemaphoreFeatures,
		has_foreign
}

// ==============================================================
// Linux DRM syncobj helpers, DMA-BUF present ring
// ==============================================================

@(private = "file")
drm_ioctl_errno :: proc(
	fd: linux.Fd,
	req: u32,
	arg: rawptr,
) -> linux.Errno {
	ret := int(linux.ioctl(fd, req, uintptr(arg)))
	if ret < 0 && ret >= -4095 {
		return linux.Errno(-ret)
	}
	return .NONE
}

@(private = "file")
drm_syncobj_create :: proc(
	drm_fd: linux.Fd,
) -> (
	handle: u32,
	ok: bool,
) {
	req := Drm_Syncobj_Create{}
	if drm_ioctl_errno(
		   drm_fd,
		   DRM_IOCTL_SYNCOBJ_CREATE,
		   &req,
	   ) !=
	   .NONE {
		return 0, false
	}
	return req.handle, true
}

@(private = "file")
drm_syncobj_destroy :: proc(drm_fd: linux.Fd, handle: u32) {
	if drm_fd < 0 || handle == 0 {
		return
	}
	req := Drm_Syncobj_Destroy {
		handle = handle,
	}
	_ = drm_ioctl_errno(drm_fd, DRM_IOCTL_SYNCOBJ_DESTROY, &req)
}

@(private = "file")
init_drm_syncobj_node :: proc(r: ^Renderer) {
	path_buf: [32]u8
	for minor in 128 ..= 135 {
		path_buf = {}
		platform.write_text(path_buf[:len(path_buf) - 1], "/dev/dri/renderD", minor)
		cpath := cstring(&path_buf[0])
		fd, err := linux.open(cpath, {.RDWR, .CLOEXEC})
		if err != .NONE {
			continue
		}
		h, hok := drm_syncobj_create(fd)
		if !hok {
			linux.close(fd)
			continue
		}
		r.drm_fd = fd
		r.drm_transfer_handle = h
		return
	}
}

@(private = "file")
create_drm_timeline_pair :: proc(
	r: ^Renderer,
) -> (
	handle: u32,
	wl_tl: u32,
	ok: bool,
) {
	h, hok := drm_syncobj_create(r.drm_fd)
	if !hok {
		platform.say("drm: DRM_IOCTL_SYNCOBJ_CREATE failed")
		return 0, 0, false
	}

	exp := Drm_Syncobj_Handle {
		handle = h,
		fd     = -1,
	}
	if err := drm_ioctl_errno(
		r.drm_fd,
		DRM_IOCTL_SYNCOBJ_HANDLE_TO_FD,
		&exp,
	); err != .NONE || exp.fd < 0 {
		platform.say("drm: SYNCOBJ_HANDLE_TO_FD: error", int(err))
		drm_syncobj_destroy(r.drm_fd, h)
		return 0, 0, false
	}
	defer linux.close(linux.Fd(exp.fd))

	tl_id, tl_ok := platform.import_syncobj_timeline(
		r.win,
		exp.fd,
	)
	if !tl_ok {
		platform.say("wayland: import_syncobj_timeline failed")
		drm_syncobj_destroy(r.drm_fd, h)
		return 0, 0, false
	}
	return h, tl_id, true
}

@(private = "file")
signal_drm_acquire_point :: proc(
	r: ^Renderer,
	dst_handle: u32,
	dst_point: u64,
	sync_fd: i32,
) -> bool {
	if sync_fd < 0 {
		h := dst_handle
		pt := dst_point
		sig := Drm_Syncobj_Timeline_Array {
			handles       = u64(uintptr(&h)),
			points        = u64(uintptr(&pt)),
			count_handles = 1,
		}
		if err := drm_ioctl_errno(
			r.drm_fd,
			DRM_IOCTL_SYNCOBJ_TIMELINE_SIGNAL,
			&sig,
		); err != .NONE {
			platform.say("drm: SYNCOBJ_TIMELINE_SIGNAL: error", int(err))
			return false
		}
		return true
	}

	imp := Drm_Syncobj_Handle {
		handle = r.drm_transfer_handle,
		flags  = DRM_SYNCOBJ_FD_TO_HANDLE_IMPORT_SYNC_FILE,
		fd     = sync_fd,
	}
	if err := drm_ioctl_errno(
		r.drm_fd,
		DRM_IOCTL_SYNCOBJ_FD_TO_HANDLE,
		&imp,
	); err != .NONE {
		platform.say("drm: SYNCOBJ_FD_TO_HANDLE: error", int(err))
		return false
	}

	xfer := Drm_Syncobj_Transfer {
		src_handle = r.drm_transfer_handle,
		dst_handle = dst_handle,
		src_point  = 0,
		dst_point  = dst_point,
	}
	if err := drm_ioctl_errno(
		r.drm_fd,
		DRM_IOCTL_SYNCOBJ_TRANSFER,
		&xfer,
	); err != .NONE {
		platform.say("drm: SYNCOBJ_TRANSFER: error", int(err))
		return false
	}
	return true
}

@(private)
destroy_dmabuf_ring :: proc(r: ^Renderer) {
	for &s in r.slots {
		if r.win != nil {
			if s.wl_buffer_id != 0 {
				platform.destroy_dmabuf_buffer(
					r.win,
					s.wl_buffer_id,
				)
			}
			if s.wl_acquire_tl != 0 {
				platform.destroy_syncobj_timeline(
					r.win,
					s.wl_acquire_tl,
				)
			}
			if s.wl_release_tl != 0 {
				platform.destroy_syncobj_timeline(
					r.win,
					s.wl_release_tl,
				)
			}
		}
		if r.drm_fd >= 0 {
			drm_syncobj_destroy(r.drm_fd, s.acquire_handle)
			drm_syncobj_destroy(r.drm_fd, s.release_handle)
		}
		if s.dmabuf_fd >= 0 {
			linux.close(linux.Fd(s.dmabuf_fd))
		}
		if r.device != nil {
			if s.sync_sem != 0 {
				r.fn.DestroySemaphore(r.device, s.sync_sem, nil)
			}
			if s.view != 0 {
				r.fn.DestroyImageView(r.device, s.view, nil)
			}
			if s.image != 0 {
				r.fn.DestroyImage(r.device, s.image, nil)
			}
			if s.memory != 0 {
				r.fn.FreeMemory(r.device, s.memory, nil)
			}
		}
		s = Present_Slot {
			dmabuf_fd = -1,
		}
	}
	r.ring_ready = false
	r.ring_cursor = 0
}

@(private = "file")
modifier_supports_dmabuf_export :: proc(
	r: ^Renderer,
	format: vk.Format,
	mod: u64,
) -> bool {
	ext_info := vk.PhysicalDeviceExternalImageFormatInfo {
		sType      = .PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO,
		handleType = {.DMA_BUF_EXT},
	}
	mod_stype :=
		vk.StructureType.PHYSICAL_DEVICE_IMAGE_DRM_FORMAT_MODIFIER_INFO_EXT
	mod_info := vk.PhysicalDeviceImageDrmFormatModifierInfoEXT {
		sType             = mod_stype,
		pNext             = &ext_info,
		drmFormatModifier = mod,
		sharingMode       = .EXCLUSIVE,
	}
	img_info := vk.PhysicalDeviceImageFormatInfo2 {
		sType  = .PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2,
		pNext  = &mod_info,
		format = format,
		type   = .D2,
		tiling = .DRM_FORMAT_MODIFIER_EXT,
		usage  = {.COLOR_ATTACHMENT},
	}
	ext_props := vk.ExternalImageFormatProperties {
		sType = .EXTERNAL_IMAGE_FORMAT_PROPERTIES,
	}
	img_props := vk.ImageFormatProperties2 {
		sType = .IMAGE_FORMAT_PROPERTIES_2,
		pNext = &ext_props,
	}
	if r.fn.GetPhysicalDeviceImageFormatProperties2(
		   r.physical_device,
		   &img_info,
		   &img_props,
	   ) !=
	   .SUCCESS {
		return false
	}
	return(
		.EXPORTABLE in
		ext_props.externalMemoryProperties.externalMemoryFeatures \
	)
}

@(private = "file")
plane_aspect_flag :: proc(plane: u32) -> vk.ImageAspectFlags {
	switch plane {
	case 0:
		return {.MEMORY_PLANE_0_EXT}
	case 1:
		return {.MEMORY_PLANE_1_EXT}
	case 2:
		return {.MEMORY_PLANE_2_EXT}
	case 3:
		return {.MEMORY_PLANE_3_EXT}
	}
	return {.MEMORY_PLANE_0_EXT}
}

@(private)
create_dmabuf_ring :: proc(
	r: ^Renderer,
	width: u32,
	height: u32,
) -> (
	ok: bool,
) {
	if width == 0 || height == 0 {
		return true
	}

	destroy_dmabuf_ring(r)
	defer if !ok {
		destroy_dmabuf_ring(r)
	}

	drm_format, comp_mods := platform.window_dmabuf_modifiers(
		r.win,
	)

	mod_list := vk.DrmFormatModifierPropertiesListEXT {
		sType = .DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT,
	}
	fmt_props := vk.FormatProperties2 {
		sType = .FORMAT_PROPERTIES_2,
		pNext = &mod_list,
	}
	r.fn.GetPhysicalDeviceFormatProperties2(
		r.physical_device,
		r.color_format,
		&fmt_props,
	)
	if mod_list.drmFormatModifierCount == 0 {
		platform.say("vulkan: GPU reports zero DRM modifiers")
		return false
	}

	gpu_mods := make(
		[]vk.DrmFormatModifierPropertiesEXT,
		mod_list.drmFormatModifierCount,
		context.temp_allocator,
	)
	mod_list.pDrmFormatModifierProperties = raw_data(gpu_mods)
	r.fn.GetPhysicalDeviceFormatProperties2(
		r.physical_device,
		r.color_format,
		&fmt_props,
	)

	req_feats := vk.FormatFeatureFlags {
		.COLOR_ATTACHMENT,
		.COLOR_ATTACHMENT_BLEND,
	}
	candidates := make([dynamic]u64, 0, len(gpu_mods), context.temp_allocator)

	for gm in gpu_mods {
		if !(gm.drmFormatModifierTilingFeatures >= req_feats) {
			continue
		}
		if gm.drmFormatModifierPlaneCount == 0 ||
		   gm.drmFormatModifierPlaneCount > 4 {
			continue
		}
		if len(comp_mods) > 0 {
			found := false
			for cm in comp_mods {
				if cm == gm.drmFormatModifier {
					found = true
					break
				}
			}
			if !found {
				continue
			}
		}
		if !modifier_supports_dmabuf_export(
			r,
			r.color_format,
			gm.drmFormatModifier,
		) {
			continue
		}
		append(&candidates, gm.drmFormatModifier)
	}

	if len(candidates) == 0 {
		platform.say("vulkan: no shared exportable DRM modifier with Wayland compositor")
		return false
	}

	list_stype :=
		vk.StructureType.IMAGE_DRM_FORMAT_MODIFIER_LIST_CREATE_INFO_EXT
	mod_create := vk.ImageDrmFormatModifierListCreateInfoEXT {
		sType                  = list_stype,
		drmFormatModifierCount = u32(len(candidates)),
		pDrmFormatModifiers    = raw_data(candidates),
	}
	ext_img := vk.ExternalMemoryImageCreateInfo {
		sType       = .EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
		pNext       = &mod_create,
		handleTypes = {.DMA_BUF_EXT},
	}
	img_info := vk.ImageCreateInfo {
		sType         = .IMAGE_CREATE_INFO,
		pNext         = &ext_img,
		imageType     = .D2,
		format        = r.color_format,
		extent        = {width, height, 1},
		mipLevels     = 1,
		arrayLayers   = 1,
		samples       = {._1},
		tiling        = .DRM_FORMAT_MODIFIER_EXT,
		usage         = {.COLOR_ATTACHMENT},
		sharingMode   = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}

	chosen_mod := u64(0)
	chosen_planes := u32(1)

	for i in 0 ..< RING_BUFFERS {
		s := &r.slots[i]
		if res := r.fn.CreateImage(
			r.device,
			&img_info,
			nil,
			&s.image,
		); res != .SUCCESS {
			failed("CreateImage (dmabuf)", res)
			return false
		}

		reqs: vk.MemoryRequirements
		r.fn.GetImageMemoryRequirements(
			r.device,
			s.image,
			&reqs,
		)
		mem_type, mok := find_memory_type(
			r,
			reqs.memoryTypeBits,
			{.DEVICE_LOCAL},
		)
		if !mok {
			platform.say("vulkan: no device-local memory for dmabuf")
			return false
		}

		ded_info := vk.MemoryDedicatedAllocateInfo {
			sType = .MEMORY_DEDICATED_ALLOCATE_INFO,
			image = s.image,
		}
		exp_alloc := vk.ExportMemoryAllocateInfo {
			sType       = .EXPORT_MEMORY_ALLOCATE_INFO,
			pNext       = &ded_info,
			handleTypes = {.DMA_BUF_EXT},
		}
		alloc_info := vk.MemoryAllocateInfo {
			sType           = .MEMORY_ALLOCATE_INFO,
			pNext           = &exp_alloc,
			allocationSize  = reqs.size,
			memoryTypeIndex = mem_type,
		}
		if res := r.fn.AllocateMemory(
			r.device,
			&alloc_info,
			nil,
			&s.memory,
		); res != .SUCCESS {
			failed("AllocateMemory (dmabuf)", res)
			return false
		}
		if res := r.fn.BindImageMemory(
			r.device,
			s.image,
			s.memory,
			0,
		); res != .SUCCESS {
			failed("BindImageMemory (dmabuf)", res)
			return false
		}

		mod_props := vk.ImageDrmFormatModifierPropertiesEXT {
			sType = .IMAGE_DRM_FORMAT_MODIFIER_PROPERTIES_EXT,
		}
		if res := r.fn.GetImageDrmFormatModifierPropertiesEXT(
			r.device,
			s.image,
			&mod_props,
		); res != .SUCCESS {
			failed("GetImageDrmFormatModifierPropertiesEXT", res)
			return false
		}
		chosen_mod = mod_props.drmFormatModifier
		chosen_planes = 1
		for gm in gpu_mods {
			if gm.drmFormatModifier == chosen_mod {
				chosen_planes = gm.drmFormatModifierPlaneCount
				break
			}
		}

		planes: [4]platform.Dmabuf_Plane
		for p in 0 ..< chosen_planes {
			sub := vk.ImageSubresource {
				aspectMask = plane_aspect_flag(p),
			}
			layout: vk.SubresourceLayout
			r.fn.GetImageSubresourceLayout(
				r.device,
				s.image,
				&sub,
				&layout,
			)
			planes[p] = platform.Dmabuf_Plane {
				offset = u32(layout.offset),
				stride = u32(layout.rowPitch),
			}
		}

		fd_info := vk.MemoryGetFdInfoKHR {
			sType      = .MEMORY_GET_FD_INFO_KHR,
			memory     = s.memory,
			handleType = {.DMA_BUF_EXT},
		}
		dmabuf_fd: c.int = -1
		if res := r.fn.GetMemoryFdKHR(
			r.device,
			&fd_info,
			&dmabuf_fd,
		); res != .SUCCESS || dmabuf_fd < 0 {
			failed("GetMemoryFdKHR", res)
			return false
		}

		buf_id, bok := platform.create_dmabuf_buffer(
			r.win,
			i32(dmabuf_fd),
			width,
			height,
			drm_format,
			chosen_mod,
			planes[:chosen_planes],
		)
		if !bok {
			linux.close(linux.Fd(dmabuf_fd))
			platform.say("wayland: create_dmabuf_buffer failed")
			return false
		}
		s.wl_buffer_id = buf_id

		exp_sem := vk.ExportSemaphoreCreateInfo {
			sType       = .EXPORT_SEMAPHORE_CREATE_INFO,
			handleTypes = {.SYNC_FD},
		}
		sem_info := vk.SemaphoreCreateInfo {
			sType = .SEMAPHORE_CREATE_INFO,
			pNext = &exp_sem,
		}
		if res := r.fn.CreateSemaphore(
			r.device,
			&sem_info,
			nil,
			&s.sync_sem,
		); res != .SUCCESS {
			linux.close(linux.Fd(dmabuf_fd))
			failed("CreateSemaphore (SYNC_FD)", res)
			return false
		}

		if r.explicit_sync {
			linux.close(linux.Fd(dmabuf_fd))
			s.dmabuf_fd = -1

			acq_h, acq_tl, aok := create_drm_timeline_pair(r)
			if !aok {
				return false
			}
			s.acquire_handle = acq_h
			s.wl_acquire_tl = acq_tl

			rel_h, rel_tl, rok := create_drm_timeline_pair(r)
			if !rok {
				return false
			}
			s.release_handle = rel_h
			s.wl_release_tl = rel_tl
		} else {
			s.dmabuf_fd = i32(dmabuf_fd)
		}

		view_info := vk.ImageViewCreateInfo {
			sType = .IMAGE_VIEW_CREATE_INFO,
			image = s.image,
			viewType = .D2,
			format = r.color_format,
			subresourceRange = vk.ImageSubresourceRange {
				aspectMask = {.COLOR},
				levelCount = 1,
				layerCount = 1,
			},
		}
		if res := r.fn.CreateImageView(
			r.device,
			&view_info,
			nil,
			&s.view,
		); res != .SUCCESS {
			failed("CreateImageView", res)
			return false
		}
	}

	r.extent = {width, height}
	r.drm_format = drm_format
	r.chosen_modifier = chosen_mod
	r.chosen_planes = chosen_planes
	r.ring_cursor = 0
	r.ring_ready = true
	return true
}

@(private = "file")
drm_syncobj_query_point :: proc(
	drm_fd: linux.Fd,
	handle: u32,
) -> (
	pt: u64,
	ok: bool,
) {
	h := handle
	q := Drm_Syncobj_Timeline_Array {
		handles       = u64(uintptr(&h)),
		points        = u64(uintptr(&pt)),
		count_handles = 1,
	}
	if drm_ioctl_errno(drm_fd, DRM_IOCTL_SYNCOBJ_QUERY, &q) !=
	   .NONE {
		return 0, false
	}
	return pt, true
}

@(private = "file")
slot_is_ready :: proc(
	drm_fd: linux.Fd,
	s: ^Present_Slot,
) -> bool {
	if s.release_point > 0 {
		cur, ok := drm_syncobj_query_point(
			drm_fd,
			s.release_handle,
		)
		if !ok || cur < s.release_point {
			return false
		}
	}
	if s.acquire_point > 0 {
		cur, ok := drm_syncobj_query_point(
			drm_fd,
			s.acquire_handle,
		)
		if !ok || cur < s.acquire_point {
			return false
		}
	}
	return true
}

@(private = "file")
wait_slot_ready :: proc(
	drm_fd: linux.Fd,
	s: ^Present_Slot,
) -> bool {
	handles: [2]u32
	points: [2]u64
	count := u32(0)

	if s.release_point > 0 {
		handles[count] = s.release_handle
		points[count] = s.release_point
		count += 1
	}
	if s.acquire_point > 0 {
		handles[count] = s.acquire_handle
		points[count] = s.acquire_point
		count += 1
	}
	if count == 0 {
		return true
	}

	for {
		w := Drm_Syncobj_Timeline_Wait {
			handles       = u64(uintptr(&handles[0])),
			points        = u64(uintptr(&points[0])),
			timeout_nsec  = max(i64),
			count_handles = count,
			flags         = DRM_SYNCOBJ_WAIT_ALL | DRM_SYNCOBJ_WAIT_FOR_SUBMIT,
		}
		err := drm_ioctl_errno(
			drm_fd,
			DRM_IOCTL_SYNCOBJ_TIMELINE_WAIT,
			&w,
		)
		if err == .EINTR {
			continue
		}
		if err != .NONE {
			platform.say("drm: SYNCOBJ_TIMELINE_WAIT: error", int(err))
			return false
		}
		return true
	}
}

@(private)
acquire_dmabuf_slot :: proc(
	r: ^Renderer,
	block: bool,
) -> (
	idx: u32,
	ok: bool,
) {
	if r.explicit_sync {
		for step in 0 ..< RING_BUFFERS {
			cand := (r.ring_cursor + u32(step)) % RING_BUFFERS
			if slot_is_ready(r.drm_fd, &r.slots[cand]) {
				r.ring_cursor = (cand + 1) % RING_BUFFERS
				return cand, true
			}
		}
		if !block {
			r.busy = true
			return 0, false
		}
		cand := r.ring_cursor
		if !wait_slot_ready(r.drm_fd, &r.slots[cand]) {
			return 0, false
		}
		r.ring_cursor = (cand + 1) % RING_BUFFERS
		return cand, true
	}

	for {
		for step in 0 ..< RING_BUFFERS {
			cand := (r.ring_cursor + u32(step)) % RING_BUFFERS
			s := &r.slots[cand]
			if platform.buffer_is_released(
				r.win,
				s.wl_buffer_id,
			) {
				if s.dmabuf_fd >= 0 {
					pfd := [1]linux.Poll_Fd {
						{
							fd = linux.Fd(s.dmabuf_fd),
							events = {.OUT},
						},
					}
					n_ready, issue := linux.poll(
						pfd[:],
						-1 if block else 0,
					)
					if issue == .EINTR do continue
					if issue != .NONE do return 0, false
					if n_ready == 0 do continue
					if .OUT not_in pfd[0].revents do return 0, false
				}
				r.ring_cursor = (cand + 1) % RING_BUFFERS
				return cand, true
			}
		}
		if !block {
			r.busy = true
			return 0, false
		}
		if !platform.wait_events(r.win, nil, 16) {
			return 0, false
		}
	}
}

// How long this thread has been running, not waiting
@(private)
thread_time :: proc() -> time.Duration {
	at, _ := linux.clock_gettime(.THREAD_CPUTIME_ID)
	return time.Duration(at.time_sec) * time.Second + time.Duration(at.time_nsec)
}

// How long this thread was ready to run, but another one had the processor
@(private)
queued_time :: proc() -> time.Duration {
	fd, problem := linux.open("/proc/thread-self/schedstat", {})
	if problem != .NONE do return 0
	defer linux.close(fd)
	text: [96]u8
	n, _ := linux.read(fd, text[:])
	words := string(text[:max(n, 0)])
	_, _ = strings.split_iterator(&words, " ") // How long it ran
	waited, _ := strings.split_iterator(&words, " ")
	ns, _ := strconv.parse_i64(waited, 10)
	return time.Duration(ns)
}
