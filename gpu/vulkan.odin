/*
Vulkan 1.3 instanced 2D SDF renderer. All backends share a single
dynamic-rendering draw and the font and image streams. Presentation
uses Wayland DMA-BUF or a Vulkan swapchain on X11 and Windows.
*/
package gpu

import "../headless"
import "../platform"
import "base:runtime"
import "core:dynlib"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import vk "vendor:vulkan"

// ==============================================================
// Constants, embedded SPIR-V, and GPU quad types
// ==============================================================

MAX_FRAMES_IN_FLIGHT :: 2
MAX_UI_QUADS         :: 65536
MAX_CLIP_RECTS       :: 256

QUAD_FLAG_GLYPH  :: u32(1)
QUAD_FLAG_IMAGE  :: u32(2)
QUAD_FLAG_STROKE :: u32(32) // bits 3 and 4 hold picture orientation
QUAD_FLAG_GRADIENT :: u32(64)
QUAD_FLAG_ARC :: u32(128)

@(private = "file")
UI_VERT_SPV :: #load("shaders/ui.vert.spv")

@(private = "file")
UI_FRAG_SPV :: #load("shaders/ui.frag.spv")

@(private = "file")
VALIDATION_LAYER_NAME :: cstring("VK_LAYER_KHRONOS_validation")

/*
Single UI primitive (solid rect, rounded bordered box, or R8
font-atlas glyph) packed into 64 bytes matching GLSL `std430`.
*/
UI_Quad :: struct #align (16) {
	rect:          [4]f32, // x, y, w, h in logical units
	uv:            [4]f32, // u0, v0, u1, v1 in atlas texels
	color:         u32,    // packed sRGB RGBA8 fill/glyph
	border_color:  u32,    // packed sRGB RGBA8 border
	corner_radius: f32,    // rounded corner radius in px
	border_width:  f32,    // border thickness in px
	clip_index:    u32,    // index into headless.Rect SSBO
	flags:         u32,    // coverage glyph or RGB image
	_pad0:         u32,    // std430 alignment padding
	_pad1:         u32,    // std430 alignment padding
}
#assert(size_of(UI_Quad) == 64)

#assert(size_of(headless.Rect) == 16)

/*
Packs sRGB 8-bit channels into `0xAABBGGRR` for `unpackUnorm4x8`.

*Does not allocate*
*/
pack_rgba :: proc "contextless" (
	r, g, b: u8,
	a: u8 = 255,
) -> u32 {
	return(
		u32(r) |
		(u32(g) << 8) |
		(u32(b) << 16) |
		(u32(a) << 24) \
	)
}

/*
Packs a `0xRRGGBB` hex literal with optional alpha into `u32`.

*Does not allocate*
*/
pack_hex :: proc "contextless" (rgb: u32, a: u8 = 255) -> u32 {
	r := u8((rgb >> 16) & 0xff)
	g := u8((rgb >> 8) & 0xff)
	b := u8(rgb & 0xff)
	return pack_rgba(r, g, b, a)
}

@(private = "file")
Push_Constants :: struct {
	screen_w: f32,
	screen_h: f32,
	texel_w:  f32,
	texel_h:  f32,
}

@(private)
Host_Buffer :: struct {
	buffer: vk.Buffer,
	memory: vk.DeviceMemory,
	mapped: rawptr,
	size:   vk.DeviceSize,
}

// ==============================================================
// Renderer state
// ==============================================================

/*
Vulkan 1.3 renderer bound to a `platform.Window`.
Destroy with `destroy_renderer` before closing the window so
presentation resources detach cleanly.
*/
Renderer :: struct {
	using present:    Present_State,
	lib:              dynlib.Library,
	win:              ^platform.Window,
	instance:         vk.Instance,
	debug_messenger:  vk.DebugUtilsMessengerEXT,
	physical_device:  vk.PhysicalDevice,
	device:           vk.Device,
	graphics_queue:   vk.Queue,
	desc_layout:      vk.DescriptorSetLayout,
	desc_pool:        vk.DescriptorPool,
	pipeline_layout:  vk.PipelineLayout,
	pipeline:         vk.Pipeline,
	cmd_pool:         vk.CommandPool,
	stream:           Image_Stream,
	desc_sets:        [MAX_FRAMES_IN_FLIGHT]vk.DescriptorSet,
	quad_bufs:        [MAX_FRAMES_IN_FLIGHT]Host_Buffer,
	clip_bufs:        [MAX_FRAMES_IN_FLIGHT]Host_Buffer,
	cmd_buffers:      [MAX_FRAMES_IN_FLIGHT]vk.CommandBuffer,
	in_flight_fences: [MAX_FRAMES_IN_FLIGHT]vk.Fence,
	clear_color:      [4]f32,
	device_type:      vk.PhysicalDeviceType,
	color_format:     vk.Format,
	extent:           vk.Extent2D,
	graphics_family:  u32,
	frame_index:      u32,
	validation_errs:  u32,
	device_name:      [vk.MAX_PHYSICAL_DEVICE_NAME_SIZE]u8,
	device_name_len:  u16,
	validation_on:    bool,
	explicit_sync:    bool,
	ring_ready:       bool,
}

/*
Outcome of a single `draw_frame` submission.
*/
Frame_Status :: enum u8 {
	Presented, // frame submitted and committed to compositor
	Recreated, // present ring recreated; redraw needed
	Minimized, // zero-sized extent; skipped draw
	Error,     // unrecoverable Vulkan or presentation failure
}

// ==============================================================
// Lifecycle
// ==============================================================

/*
Initializes Vulkan 1.3 over an open `platform.Window`, creates
the present ring, uploads the single R8
font atlas texture, allocates persistent-mapped quad
and clip buffers, and builds the SDF UI pipeline.

Inputs:
- r: Caller-owned zeroed `Renderer` struct.
- win: Open `^platform.Window` providing the display surface and size.
- atlas_w: Font atlas width in pixels.
- atlas_pixels: Single-channel R8 coverage pixels (`w * h`).

Returns:
- ok: `true` if Vulkan 1.3 initialized cleanly on hardware GPU.
*/
init_renderer :: proc(
	r: ^Renderer,
	win: ^platform.Window,
	atlas_w: u32,
	atlas_pixels: []u8,
) -> (
	ok: bool,
) {
	r^ = Renderer {
		win          = win,
		color_format = .B8G8R8A8_SRGB,
	}
	when ODIN_OS == .Linux do reset_present(r)
	defer if !ok {
		destroy_renderer(r)
	}

	lib, lib_ok := dynlib.load_library(
		platform.VULKAN_LOADER_LIB,
	)
	if !lib_ok {
		fmt.eprintf(
			"vulkan: failed to load %s\n",
			platform.VULKAN_LOADER_LIB,
		)
		return false
	}
	r.lib = lib

	get_proc, proc_ok := dynlib.symbol_address(
		lib,
		"vkGetInstanceProcAddr",
	)
	if !proc_ok || get_proc == nil {
		fmt.eprintln("vulkan: vkGetInstanceProcAddr missing")
		return false
	}
	vk.load_proc_addresses_global(get_proc)

	if !create_instance(r) {
		return false
	}
	vk.load_proc_addresses_instance(r.instance)

	if r.validation_on {
		setup_debug_messenger(r)
	}

	if !init_surface(r) || !pick_physical_device(r) {
		return false
	}
	if !create_logical_device(r) {
		return false
	}
	vk.load_proc_addresses_device(r.device)
	vk.GetDeviceQueue(
		r.device,
		r.graphics_family,
		0,
		&r.graphics_queue,
	)

	width, height := platform.buffer_size(win)
	if !create_present_ring(r, width, height) {
		return false
	}
	if !create_command_and_sync(r) {
		return false
	}
	if !queue_font(r, atlas_w, atlas_pixels) {
		return false
	}
	if !create_ui_buffers_and_descriptors(r) {
		return false
	}
	if !create_ui_pipeline(r) {
		return false
	}

	return true
}

/*
Waits for GPU work to drain and releases every Vulkan and
native presentation handle in reverse dependency order.
Must run before closing the window.
*/
destroy_renderer :: proc(r: ^Renderer) {
	if r.device != nil {
		vk.DeviceWaitIdle(r.device)

		for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
			destroy_host_buffer(r.device, &r.quad_bufs[i])
			destroy_host_buffer(r.device, &r.clip_bufs[i])
			if r.in_flight_fences[i] != 0 {
				vk.DestroyFence(
					r.device,
					r.in_flight_fences[i],
					nil,
				)
			}
		}

		destroy_images(r)

		if r.desc_pool != 0 {
			vk.DestroyDescriptorPool(r.device, r.desc_pool, nil)
		}
		if r.pipeline != 0 {
			vk.DestroyPipeline(r.device, r.pipeline, nil)
		}
		if r.pipeline_layout != 0 {
			vk.DestroyPipelineLayout(
				r.device,
				r.pipeline_layout,
				nil,
			)
		}
		if r.desc_layout != 0 {
			vk.DestroyDescriptorSetLayout(
				r.device,
				r.desc_layout,
				nil,
			)
		}
		if r.cmd_pool != 0 {
			vk.DestroyCommandPool(r.device, r.cmd_pool, nil)
		}

		destroy_present_ring(r)
		vk.DestroyDevice(r.device, nil)
	}

	destroy_surface(r)
	if r.instance != nil {
		if r.debug_messenger != 0 &&
		   vk.DestroyDebugUtilsMessengerEXT != nil {
			vk.DestroyDebugUtilsMessengerEXT(
				r.instance,
				r.debug_messenger,
				nil,
			)
		}
		vk.DestroyInstance(r.instance, nil)
	}

	if r.lib != nil {
		dynlib.unload_library(r.lib)
	}
	r^ = {}
	when ODIN_OS == .Linux do reset_present(r)
}

/*
Returns the selected GPU's hardware name slice.
*/
renderer_device_name :: proc(r: ^Renderer) -> string {
	return string(r.device_name[:r.device_name_len])
}

presentation_name :: proc(r: ^Renderer) -> string {
	when ODIN_OS == .Windows do return "Win32 swapchain"
	if r.surface != 0 do return "X11 swapchain"
	return(
		"Wayland DMA-BUF with explicit sync" if r.explicit_sync else "Wayland DMA-BUF" \
	)
}

// ==============================================================
// Frame rendering and resize
// ==============================================================

/*
Change the presentation buffers on resize. Only a new display
density requires another font image. Keep the pipeline alive.
*/
resize_renderer :: proc(r: ^Renderer, pixels: []u8) -> bool {
	width, height := platform.buffer_size(r.win)
	resize :=
		!r.ring_ready ||
		width != r.extent.width ||
		height != r.extent.height
	if len(pixels) > 0 && !queue_font(r, r.stream.width, pixels) do return false
	if !resize do return true
	vk.DeviceWaitIdle(r.device)
	return create_present_ring(r, width, height)
}

// Borrow the mapped quad buffer only if the previous submission is done.
// A busy slot can keep rendering while the CPU builds its next frame.
map_quads :: proc(r: ^Renderer) -> []UI_Quad {
	i := r.frame_index
	if !r.ring_ready do return nil
	if vk.WaitForFences(r.device, 1, &r.in_flight_fences[i], true, 0) != .SUCCESS do return nil
	// Keep one overflow slot so draw_frame can reject an oversized frame.
	return slice.from_ptr(
		cast(^UI_Quad)r.quad_bufs[i].mapped,
		MAX_UI_QUADS + 1,
	)
}

// Frame fences protect command buffers, streamed images and acquisition
// semaphores. Each present semaphore follows its image until reacquired.
draw_frame :: proc(
	r: ^Renderer,
	quads: []UI_Quad,
	clips: []headless.Rect,
) -> Frame_Status {
	if len(clips) > MAX_CLIP_RECTS ||
	   len(quads) > MAX_UI_QUADS {
		fmt.eprintf(
			"vulkan: frame exceeds buffer capacity (%d clips, %d quads)\n",
			len(clips),
			len(quads),
		)
		return .Error
	}
	if r.win.native.minimized || !r.ring_ready {
		return .Minimized
	}

	fi := r.frame_index
	fence := r.in_flight_fences[fi]
	direct := raw_data(quads) == r.quad_bufs[fi].mapped
	if !direct {
		if res := vk.WaitForFences(
			r.device,
			1,
			&fence,
			true,
			max(u64),
		); res != .SUCCESS {
			fmt.eprintf("vulkan: WaitForFences: %v\n", res)
			return .Error
		}
	}

	slot_idx, slot_ok := acquire_present_slot(r)
	if !slot_ok {
		if r.win.resized do return .Recreated
		return .Error
	}
	// Waiting for an implicit-sync slot can dispatch a Wayland configure.
	if r.surface == 0 && r.win.resized do return .Recreated
	slot := &r.slots[slot_idx]
	if res := vk.ResetFences(r.device, 1, &fence);
	   res != .SUCCESS {
		fmt.eprintf("vulkan: ResetFences: %v\n", res)
		return .Error
	}

	quad_count := len(quads)
	if quad_count > 0 && !direct {
		mem.copy(
			r.quad_bufs[fi].mapped,
			raw_data(quads),
			quad_count * size_of(UI_Quad),
		)
	}

	// The root clip also defines the logical viewport at the user's zoom.
	screen := [2]f32{f32(r.win.width), f32(r.win.height)}
	clip_count := len(clips)
	if clip_count > 0 {
		screen = {clips[0].w, clips[0].h}
		mem.copy(
			r.clip_bufs[fi].mapped,
			raw_data(clips),
			clip_count * size_of(headless.Rect),
		)
	} else {
		full := headless.Rect {
			x = 0,
			y = 0,
			w = f32(r.win.width),
			h = f32(r.win.height),
		}
		mem.copy(
			r.clip_bufs[fi].mapped,
			&full,
			size_of(headless.Rect),
		)
	}

	cmd := r.cmd_buffers[fi]
	if res := vk.ResetCommandBuffer(cmd, {}); res != .SUCCESS {
		fmt.eprintf("vulkan: ResetCommandBuffer: %v\n", res)
		return .Error
	}

	if !record_ui_commands(
		r,
		cmd,
		fi,
		slot_idx,
		u32(quad_count),
		screen,
	) {
		return .Error
	}

	cmd_info := vk.CommandBufferSubmitInfo {
		sType         = .COMMAND_BUFFER_SUBMIT_INFO,
		commandBuffer = cmd,
	}
	signal_info := vk.SemaphoreSubmitInfo {
		sType     = .SEMAPHORE_SUBMIT_INFO,
		semaphore = slot.sync_sem,
		stageMask = {.COLOR_ATTACHMENT_OUTPUT},
	}
	submit_info := vk.SubmitInfo2 {
		sType                    = .SUBMIT_INFO_2,
		commandBufferInfoCount   = 1,
		pCommandBufferInfos      = &cmd_info,
		signalSemaphoreInfoCount = 1,
		pSignalSemaphoreInfos    = &signal_info,
	}
	wait_info: vk.SemaphoreSubmitInfo
	if r.surface != 0 {
		wait_info = {
			sType     = .SEMAPHORE_SUBMIT_INFO,
			semaphore = r.acquired[fi],
			stageMask = {.COLOR_ATTACHMENT_OUTPUT},
		}
		submit_info.waitSemaphoreInfoCount = 1
		submit_info.pWaitSemaphoreInfos = &wait_info
	}
	if res := vk.QueueSubmit2(
		r.graphics_queue,
		1,
		&submit_info,
		fence,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: QueueSubmit2: %v\n", res)
		return .Error
	}

	result := present_slot(r, slot_idx)
	r.frame_index = (fi + 1) % MAX_FRAMES_IN_FLIGHT
	return result
}

// ==============================================================
// Instance, validation, and device setup
// ==============================================================

@(private = "file")
create_instance :: proc(r: ^Renderer) -> bool {
	api_ver: u32 = vk.API_VERSION_1_0
	if vk.EnumerateInstanceVersion != nil {
		vk.EnumerateInstanceVersion(&api_ver)
	}
	if api_ver < vk.API_VERSION_1_3 {
		fmt.eprintf(
			"vulkan: loader supports %d.%d, need 1.3+\n",
			vk.API_VERSION_MAJOR(api_ver),
			vk.API_VERSION_MINOR(api_ver),
		)
		return false
	}

	exts: [3]cstring
	ext_count := u32(0)
	when ODIN_OS == .Windows {
		exts[0] = vk.KHR_SURFACE_EXTENSION_NAME
		exts[1] = vk.KHR_WIN32_SURFACE_EXTENSION_NAME
		ext_count = 2
	} else {
		if r.win.native.x11.display != nil {
			exts[0] = vk.KHR_SURFACE_EXTENSION_NAME
			exts[1] = vk.KHR_XLIB_SURFACE_EXTENSION_NAME
			ext_count = 2
		}
	}

	layers := [1]cstring{VALIDATION_LAYER_NAME}
	layer_count := u32(0)

	when ODIN_DEBUG {
		if has_instance_layer(VALIDATION_LAYER_NAME) &&
		   has_instance_extension(
			   vk.EXT_DEBUG_UTILS_EXTENSION_NAME,
		   ) {
			r.validation_on = true
			exts[ext_count] = vk.EXT_DEBUG_UTILS_EXTENSION_NAME
			ext_count += 1
			layer_count = 1
		}
	}

	app_info := vk.ApplicationInfo {
		sType            = .APPLICATION_INFO,
		pApplicationName = r.win.app_id,
		pEngineName      = "Skjar",
		apiVersion       = vk.API_VERSION_1_3,
	}

	layer_ptr: [^]cstring
	if layer_count > 0 {
		layer_ptr = raw_data(layers[:])
	}
	ext_ptr: [^]cstring
	if ext_count > 0 {
		ext_ptr = raw_data(exts[:])
	}
	dbg_info := make_debug_messenger_info(r)
	create_info := vk.InstanceCreateInfo {
		sType                   = .INSTANCE_CREATE_INFO,
		pNext                   = &dbg_info if r.validation_on else nil,
		pApplicationInfo        = &app_info,
		enabledLayerCount       = layer_count,
		ppEnabledLayerNames     = layer_ptr,
		enabledExtensionCount   = ext_count,
		ppEnabledExtensionNames = ext_ptr,
	}

	if res := vk.CreateInstance(&create_info, nil, &r.instance);
	   res != .SUCCESS {
		fmt.eprintf("vulkan: CreateInstance: %v\n", res)
		return false
	}
	return true
}

@(private = "file")
has_instance_layer :: proc(name: cstring) -> bool {
	count: u32
	if vk.EnumerateInstanceLayerProperties(&count, nil) !=
		   .SUCCESS ||
	   count == 0 {
		return false
	}
	props := make([]vk.LayerProperties, count)
	defer delete(props)
	if vk.EnumerateInstanceLayerProperties(
		   &count,
		   raw_data(props),
	   ) !=
	   .SUCCESS {
		return false
	}
	want := string(name)
	for &p in props {
		if cstr_buf_to_string(p.layerName[:]) == want {
			return true
		}
	}
	return false
}

@(private = "file")
has_instance_extension :: proc(name: cstring) -> bool {
	count: u32
	if vk.EnumerateInstanceExtensionProperties(
		   nil,
		   &count,
		   nil,
	   ) !=
		   .SUCCESS ||
	   count == 0 {
		return false
	}
	props := make([]vk.ExtensionProperties, count)
	defer delete(props)
	if vk.EnumerateInstanceExtensionProperties(
		   nil,
		   &count,
		   raw_data(props),
	   ) !=
	   .SUCCESS {
		return false
	}
	want := string(name)
	for &p in props {
		if cstr_buf_to_string(p.extensionName[:]) == want {
			return true
		}
	}
	return false
}

@(private = "file")
make_debug_messenger_info :: proc(
	r: ^Renderer,
) -> vk.DebugUtilsMessengerCreateInfoEXT {
	return vk.DebugUtilsMessengerCreateInfoEXT {
		sType = .DEBUG_UTILS_MESSENGER_CREATE_INFO_EXT,
		messageSeverity = {.WARNING, .ERROR},
		messageType = {.GENERAL, .VALIDATION, .PERFORMANCE},
		pfnUserCallback = debug_utils_callback,
		pUserData = r,
	}
}

@(private = "file")
setup_debug_messenger :: proc(r: ^Renderer) {
	if vk.CreateDebugUtilsMessengerEXT == nil {
		return
	}
	info := make_debug_messenger_info(r)
	_ = vk.CreateDebugUtilsMessengerEXT(
		r.instance,
		&info,
		nil,
		&r.debug_messenger,
	)
}

@(private = "file")
debug_utils_callback :: proc "system" (
	severity: vk.DebugUtilsMessageSeverityFlagsEXT,
	types: vk.DebugUtilsMessageTypeFlagsEXT,
	data: ^vk.DebugUtilsMessengerCallbackDataEXT,
	user: rawptr,
) -> b32 {
	context = runtime.default_context()
	_ = types
	if user != nil && (.ERROR in severity) {
		r := cast(^Renderer)user
		r.validation_errs += 1
	}
	tag := "WARN"
	if .ERROR in severity {
		tag = "ERROR"
	}
	if data != nil && data.pMessage != nil {
		fmt.eprintf("vulkan[%s]: %s\n", tag, data.pMessage)
	}
	return false
}

@(private = "file")
pick_physical_device :: proc(r: ^Renderer) -> bool {
	count: u32
	if vk.EnumeratePhysicalDevices(r.instance, &count, nil) !=
		   .SUCCESS ||
	   count == 0 {
		fmt.eprintln("vulkan: no physical devices found")
		return false
	}

	devs := make([]vk.PhysicalDevice, count)
	defer delete(devs)
	if vk.EnumeratePhysicalDevices(
		   r.instance,
		   &count,
		   raw_data(devs),
	   ) !=
	   .SUCCESS {
		fmt.eprintln("vulkan: EnumeratePhysicalDevices failed")
		return false
	}

	best_score := -1
	best_dev: vk.PhysicalDevice
	best_gfx := u32(0)
	best_foreign := false
	best_explicit := false
	best_props: vk.PhysicalDeviceProperties

	for dev in devs {
		props: vk.PhysicalDeviceProperties
		vk.GetPhysicalDeviceProperties(dev, &props)

		// Refuse silent CPU software rasterizers (e.g. llvmpipe).
		if props.deviceType == .CPU {
			continue
		}
		if props.apiVersion < vk.API_VERSION_1_3 {
			continue
		}

		has_foreign, can_explicit := false, false
		if r.surface != 0 {
			if !supports_swapchain(r, dev) do continue
		} else {
			when ODIN_OS == .Linux {
				supported: bool
				supported, has_foreign =
					check_dmabuf_extensions(dev)
				if !supported do continue
				can_explicit =
					r.drm_fd >= 0 &&
					platform.window_has_explicit_sync(r.win)
			}
		}

		feats13 := vk.PhysicalDeviceVulkan13Features {
				sType = .PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
			}
		feats2 := vk.PhysicalDeviceFeatures2 {
				sType = .PHYSICAL_DEVICE_FEATURES_2,
				pNext = &feats13,
			}
		vk.GetPhysicalDeviceFeatures2(dev, &feats2)
		if !feats13.dynamicRendering ||
		   !feats13.synchronization2 {
			continue
		}

		gfx, qok := find_graphics_queue_family(r, dev)
		if !qok {
			continue
		}

		score := 10
		switch props.deviceType {
		case .DISCRETE_GPU:
			score = 100
		case .INTEGRATED_GPU:
			score = 50
		case .VIRTUAL_GPU, .OTHER, .CPU:
			score = 10
		}
		if can_explicit {
			score += 5
		}

		if score > best_score {
			best_score = score
			best_dev = dev
			best_gfx = gfx
			best_foreign = has_foreign
			best_explicit = can_explicit
			best_props = props
		}
	}

	if best_score < 0 {
		fmt.eprintln(
			"vulkan: no hardware Vulkan 1.3 GPU with display support found " +
			"(CPU fallback disabled)",
		)
		return false
	}

	r.physical_device = best_dev
	r.graphics_family = best_gfx
	when ODIN_OS == .Linux {
		r.has_foreign_queue = best_foreign
		r.foreign_queue_family =
			QUEUE_FAMILY_FOREIGN if best_foreign else vk.QUEUE_FAMILY_EXTERNAL
	}
	r.explicit_sync = best_explicit
	r.device_type = best_props.deviceType
	name := cstr_buf_to_string(best_props.deviceName[:])
	copy(r.device_name[:], name)
	r.device_name_len = u16(len(name))
	return true
}

@(private = "file")
find_graphics_queue_family :: proc(
	r: ^Renderer,
	dev: vk.PhysicalDevice,
) -> (
	gfx: u32,
	ok: bool,
) {
	count: u32
	vk.GetPhysicalDeviceQueueFamilyProperties(dev, &count, nil)
	if count == 0 {
		return 0, false
	}

	fams := make([]vk.QueueFamilyProperties, count)
	defer delete(fams)
	vk.GetPhysicalDeviceQueueFamilyProperties(
		dev,
		&count,
		raw_data(fams),
	)

	for i in 0 ..< count {
		if .GRAPHICS in fams[i].queueFlags {
			if r.surface != 0 {
				supported: b32
				if vk.GetPhysicalDeviceSurfaceSupportKHR(dev, i, r.surface, &supported) != .SUCCESS || !supported do continue
			}
			return i, true
		}
	}
	return 0, false
}

@(private = "file")
create_logical_device :: proc(r: ^Renderer) -> bool {
	prio := f32(1.0)
	queue_info := vk.DeviceQueueCreateInfo {
			sType            = .DEVICE_QUEUE_CREATE_INFO,
			queueFamilyIndex = r.graphics_family,
			queueCount       = 1,
			pQueuePriorities = &prio,
		}

	dev_exts: [5]cstring
	ext_count: u32
	if r.surface != 0 {
		dev_exts[0], ext_count =
			vk.KHR_SWAPCHAIN_EXTENSION_NAME, 1
	} else {
		when ODIN_OS == .Linux {
			dev_exts = {
				vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
				vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
				vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME,
				vk.KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME,
				vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME,
			}
			ext_count = u32(5 if r.has_foreign_queue else 4)
		}
	}

	feats13 := vk.PhysicalDeviceVulkan13Features {
		sType            = .PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
		synchronization2 = true,
		dynamicRendering = true,
	}
	info := vk.DeviceCreateInfo {
		sType                   = .DEVICE_CREATE_INFO,
		pNext                   = &feats13,
		queueCreateInfoCount    = 1,
		pQueueCreateInfos       = &queue_info,
		enabledExtensionCount   = ext_count,
		ppEnabledExtensionNames = raw_data(dev_exts[:]),
	}
	if res := vk.CreateDevice(
		r.physical_device,
		&info,
		nil,
		&r.device,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: CreateDevice: %v\n", res)
		return false
	}
	return true
}

// ==============================================================
// Memory, host buffers, font atlas, and descriptors
// ==============================================================

@(private)
find_memory_type :: proc(
	phys: vk.PhysicalDevice,
	type_bits: u32,
	required: vk.MemoryPropertyFlags,
	preferred: vk.MemoryPropertyFlags = {},
) -> (
	idx: u32,
	ok: bool,
) {
	props: vk.PhysicalDeviceMemoryProperties
	vk.GetPhysicalDeviceMemoryProperties(phys, &props)

	if preferred != {} {
		want := required + preferred
		for i in 0 ..< props.memoryTypeCount {
			if (type_bits & (1 << i)) != 0 &&
			   (props.memoryTypes[i].propertyFlags >= want) {
				return i, true
			}
		}
	}

	for i in 0 ..< props.memoryTypeCount {
		if (type_bits & (1 << i)) != 0 &&
		   (props.memoryTypes[i].propertyFlags >= required) {
			return i, true
		}
	}
	return 0, false
}

@(private)
create_host_buffer :: proc(
	r: ^Renderer,
	size: vk.DeviceSize,
	usage: vk.BufferUsageFlags,
	out: ^Host_Buffer,
) -> bool {
	buf_info := vk.BufferCreateInfo {
		sType       = .BUFFER_CREATE_INFO,
		size        = size,
		usage       = usage,
		sharingMode = .EXCLUSIVE,
	}
	if res := vk.CreateBuffer(
		r.device,
		&buf_info,
		nil,
		&out.buffer,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: CreateBuffer: %v\n", res)
		return false
	}

	reqs: vk.MemoryRequirements
	vk.GetBufferMemoryRequirements(r.device, out.buffer, &reqs)

	mem_type, mok := find_memory_type(
		r.physical_device,
		reqs.memoryTypeBits,
		{.HOST_VISIBLE, .HOST_COHERENT},
		{.DEVICE_LOCAL},
	)
	if !mok {
		fmt.eprintln("vulkan: no host-visible coherent memory")
		return false
	}

	alloc_info := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		allocationSize  = reqs.size,
		memoryTypeIndex = mem_type,
	}
	if res := vk.AllocateMemory(
		r.device,
		&alloc_info,
		nil,
		&out.memory,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: AllocateMemory: %v\n", res)
		return false
	}

	if res := vk.BindBufferMemory(
		r.device,
		out.buffer,
		out.memory,
		0,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: BindBufferMemory: %v\n", res)
		return false
	}

	if res := vk.MapMemory(
		r.device,
		out.memory,
		0,
		size,
		{},
		&out.mapped,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: MapMemory: %v\n", res)
		return false
	}

	out.size = size
	return true
}

@(private)
destroy_host_buffer :: proc(dev: vk.Device, hb: ^Host_Buffer) {
	if hb.mapped != nil && hb.memory != 0 {
		vk.UnmapMemory(dev, hb.memory)
		hb.mapped = nil
	}
	if hb.buffer != 0 {
		vk.DestroyBuffer(dev, hb.buffer, nil)
		hb.buffer = 0
	}
	if hb.memory != 0 {
		vk.FreeMemory(dev, hb.memory, nil)
		hb.memory = 0
	}
	hb.size = 0
}

@(private = "file")
create_ui_buffers_and_descriptors :: proc(
	r: ^Renderer,
) -> bool {
	quad_bytes := vk.DeviceSize(
		(MAX_UI_QUADS + 1) * size_of(UI_Quad),
	)
	clip_bytes := vk.DeviceSize(
		MAX_CLIP_RECTS * size_of(headless.Rect),
	)

	for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
		if !create_host_buffer(
			r,
			quad_bytes,
			{.STORAGE_BUFFER},
			&r.quad_bufs[i],
		) {
			return false
		}
		if !create_host_buffer(
			r,
			clip_bytes,
			{.STORAGE_BUFFER},
			&r.clip_bufs[i],
		) {
			return false
		}
	}

	bindings := [4]vk.DescriptorSetLayoutBinding {
		{
			binding = 0,
			descriptorType = .STORAGE_BUFFER,
			descriptorCount = 1,
			stageFlags = {.VERTEX},
		},
		{
			binding = 1,
			descriptorType = .STORAGE_BUFFER,
			descriptorCount = 1,
			stageFlags = {.FRAGMENT},
		},
		{
			binding = 2,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			descriptorCount = 1,
			stageFlags = {.FRAGMENT},
		},
		{
			binding = 3,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			descriptorCount = 1,
			stageFlags = {.FRAGMENT},
		},
	}
	dsl_info := vk.DescriptorSetLayoutCreateInfo {
		sType        = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = len(bindings),
		pBindings    = raw_data(bindings[:]),
	}
	if res := vk.CreateDescriptorSetLayout(
		r.device,
		&dsl_info,
		nil,
		&r.desc_layout,
	); res != .SUCCESS {
		fmt.eprintf(
			"vulkan: CreateDescriptorSetLayout: %v\n",
			res,
		)
		return false
	}

	pool_sizes := [2]vk.DescriptorPoolSize {
		{
			type = .STORAGE_BUFFER,
			descriptorCount = 2 * MAX_FRAMES_IN_FLIGHT,
		},
		{
			type = .COMBINED_IMAGE_SAMPLER,
			descriptorCount = 2 * MAX_FRAMES_IN_FLIGHT,
		},
	}
	pool_info := vk.DescriptorPoolCreateInfo {
		sType         = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets       = MAX_FRAMES_IN_FLIGHT,
		poolSizeCount = len(pool_sizes),
		pPoolSizes    = raw_data(pool_sizes[:]),
	}
	if res := vk.CreateDescriptorPool(
		r.device,
		&pool_info,
		nil,
		&r.desc_pool,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: CreateDescriptorPool: %v\n", res)
		return false
	}

	layouts: [MAX_FRAMES_IN_FLIGHT]vk.DescriptorSetLayout
	for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
		layouts[i] = r.desc_layout
	}
	alloc_info := vk.DescriptorSetAllocateInfo {
		sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool     = r.desc_pool,
		descriptorSetCount = MAX_FRAMES_IN_FLIGHT,
		pSetLayouts        = raw_data(layouts[:]),
	}
	if res := vk.AllocateDescriptorSets(
		r.device,
		&alloc_info,
		raw_data(r.desc_sets[:]),
	); res != .SUCCESS {
		fmt.eprintf("vulkan: AllocateDescriptorSets: %v\n", res)
		return false
	}

	return true
}

@(private)
write_ui_descriptors :: proc(r: ^Renderer, i: u32) {
	img_info := vk.DescriptorImageInfo {
		sampler     = r.stream.font.sampler,
		imageView   = r.stream.font.view,
		imageLayout = .SHADER_READ_ONLY_OPTIMAL,
	}
	art := img_info
	if r.stream.pictures.view != 0 {
		art.sampler, art.imageView =
			r.stream.pictures.sampler, r.stream.pictures.view
	}
	q_info := vk.DescriptorBufferInfo {
		buffer = r.quad_bufs[i].buffer,
		offset = 0,
		range  = r.quad_bufs[i].size,
	}
	c_info := vk.DescriptorBufferInfo {
		buffer = r.clip_bufs[i].buffer,
		offset = 0,
		range  = r.clip_bufs[i].size,
	}
	writes := [4]vk.WriteDescriptorSet {
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.desc_sets[i],
			dstBinding = 0,
			descriptorCount = 1,
			descriptorType = .STORAGE_BUFFER,
			pBufferInfo = &q_info,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.desc_sets[i],
			dstBinding = 1,
			descriptorCount = 1,
			descriptorType = .STORAGE_BUFFER,
			pBufferInfo = &c_info,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.desc_sets[i],
			dstBinding = 2,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &img_info,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.desc_sets[i],
			dstBinding = 3,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &art,
		},
	}
	vk.UpdateDescriptorSets(
		r.device,
		len(writes),
		raw_data(writes[:]),
		0,
		nil,
	)
}

@(private = "file")
create_shader_module :: proc(
	device: vk.Device,
	bytes: []u8,
) -> (
	mod: vk.ShaderModule,
	ok: bool,
) {
	if len(bytes) == 0 || (len(bytes) & 3) != 0 {
		return 0, false
	}
	words := make([]u32, len(bytes) / 4)
	defer delete(words)
	mem.copy(raw_data(words), raw_data(bytes), len(bytes))

	info := vk.ShaderModuleCreateInfo {
		sType    = .SHADER_MODULE_CREATE_INFO,
		codeSize = len(bytes),
		pCode    = raw_data(words),
	}
	if res := vk.CreateShaderModule(device, &info, nil, &mod);
	   res != .SUCCESS {
		fmt.eprintf("vulkan: CreateShaderModule: %v\n", res)
		return 0, false
	}
	return mod, true
}

@(private = "file")
create_ui_pipeline :: proc(r: ^Renderer) -> bool {
	vert_mod, vok := create_shader_module(r.device, UI_VERT_SPV)
	if !vok {
		return false
	}
	defer vk.DestroyShaderModule(r.device, vert_mod, nil)

	frag_mod, fok := create_shader_module(r.device, UI_FRAG_SPV)
	if !fok {
		return false
	}
	defer vk.DestroyShaderModule(r.device, frag_mod, nil)

	push_range := vk.PushConstantRange {
		stageFlags = {.VERTEX},
		offset     = 0,
		size       = size_of(Push_Constants),
	}
	set_layout := r.desc_layout
	layout_info := vk.PipelineLayoutCreateInfo {
		sType                  = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount         = 1,
		pSetLayouts            = &set_layout,
		pushConstantRangeCount = 1,
		pPushConstantRanges    = &push_range,
	}
	if res := vk.CreatePipelineLayout(
		r.device,
		&layout_info,
		nil,
		&r.pipeline_layout,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: CreatePipelineLayout: %v\n", res)
		return false
	}

	stages := [2]vk.PipelineShaderStageCreateInfo {
		{
			sType = .PIPELINE_SHADER_STAGE_CREATE_INFO,
			stage = {.VERTEX},
			module = vert_mod,
			pName = "main",
		},
		{
			sType = .PIPELINE_SHADER_STAGE_CREATE_INFO,
			stage = {.FRAGMENT},
			module = frag_mod,
			pName = "main",
		},
	}

	vertex_input := vk.PipelineVertexInputStateCreateInfo {
		sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
	}
	input_assembly := vk.PipelineInputAssemblyStateCreateInfo {
		sType    = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
		topology = .TRIANGLE_STRIP,
	}
	viewport_state := vk.PipelineViewportStateCreateInfo {
		sType         = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
		viewportCount = 1,
		scissorCount  = 1,
	}
	rasterizer := vk.PipelineRasterizationStateCreateInfo {
		sType       = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
		polygonMode = .FILL,
		cullMode    = {.BACK},
		frontFace   = .CLOCKWISE,
		lineWidth   = 1.0,
	}
	multisample := vk.PipelineMultisampleStateCreateInfo {
		sType                = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
		rasterizationSamples = {._1},
	}
	blend_att := vk.PipelineColorBlendAttachmentState {
		blendEnable         = true,
		srcColorBlendFactor = .SRC_ALPHA,
		dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA,
		colorBlendOp        = .ADD,
		srcAlphaBlendFactor = .ONE,
		dstAlphaBlendFactor = .ONE_MINUS_SRC_ALPHA,
		alphaBlendOp        = .ADD,
		colorWriteMask      = {.R, .G, .B, .A},
	}
	color_blend := vk.PipelineColorBlendStateCreateInfo {
		sType           = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
		attachmentCount = 1,
		pAttachments    = &blend_att,
	}
	dyn_states := [2]vk.DynamicState{.VIEWPORT, .SCISSOR}
	dynamic_state := vk.PipelineDynamicStateCreateInfo {
		sType             = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
		dynamicStateCount = len(dyn_states),
		pDynamicStates    = raw_data(dyn_states[:]),
	}

	color_fmt := r.color_format
	rendering_info := vk.PipelineRenderingCreateInfo {
		sType                   = .PIPELINE_RENDERING_CREATE_INFO,
		colorAttachmentCount    = 1,
		pColorAttachmentFormats = &color_fmt,
	}

	pipe_info := vk.GraphicsPipelineCreateInfo {
		sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
		pNext               = &rendering_info,
		stageCount          = len(stages),
		pStages             = raw_data(stages[:]),
		pVertexInputState   = &vertex_input,
		pInputAssemblyState = &input_assembly,
		pViewportState      = &viewport_state,
		pRasterizationState = &rasterizer,
		pMultisampleState   = &multisample,
		pColorBlendState    = &color_blend,
		pDynamicState       = &dynamic_state,
		layout              = r.pipeline_layout,
	}
	if res := vk.CreateGraphicsPipelines(
		r.device,
		0,
		1,
		&pipe_info,
		nil,
		&r.pipeline,
	); res != .SUCCESS {
		fmt.eprintf(
			"vulkan: CreateGraphicsPipelines: %v\n",
			res,
		)
		return false
	}
	return true
}

@(private = "file")
create_command_and_sync :: proc(r: ^Renderer) -> bool {
	pool_info := vk.CommandPoolCreateInfo {
		sType            = .COMMAND_POOL_CREATE_INFO,
		flags            = {.RESET_COMMAND_BUFFER},
		queueFamilyIndex = r.graphics_family,
	}
	if res := vk.CreateCommandPool(
		r.device,
		&pool_info,
		nil,
		&r.cmd_pool,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: CreateCommandPool: %v\n", res)
		return false
	}

	alloc_info := vk.CommandBufferAllocateInfo {
		sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool        = r.cmd_pool,
		level              = .PRIMARY,
		commandBufferCount = MAX_FRAMES_IN_FLIGHT,
	}
	if res := vk.AllocateCommandBuffers(
		r.device,
		&alloc_info,
		raw_data(r.cmd_buffers[:]),
	); res != .SUCCESS {
		fmt.eprintf("vulkan: AllocateCommandBuffers: %v\n", res)
		return false
	}

	fence_info := vk.FenceCreateInfo {
		sType = .FENCE_CREATE_INFO,
		flags = {.SIGNALED},
	}
	for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
		if res := vk.CreateFence(
			r.device,
			&fence_info,
			nil,
			&r.in_flight_fences[i],
		); res != .SUCCESS {
			fmt.eprintf("vulkan: CreateFence: %v\n", res)
			return false
		}
	}
	return true
}

@(private = "file")
record_ui_commands :: proc(
	r: ^Renderer,
	cmd: vk.CommandBuffer,
	frame_idx: u32,
	slot_idx: u32,
	quad_count: u32,
	screen: [2]f32,
) -> bool {
	slot := &r.slots[slot_idx]
	begin_info := vk.CommandBufferBeginInfo {
		sType = .COMMAND_BUFFER_BEGIN_INFO,
		flags = {.ONE_TIME_SUBMIT},
	}
	if res := vk.BeginCommandBuffer(cmd, &begin_info);
	   res != .SUCCESS {
		fmt.eprintf("vulkan: BeginCommandBuffer: %v\n", res)
		return false
	}

	record_images(r, cmd, frame_idx)
	color_range := vk.ImageSubresourceRange {
		aspectMask = {.COLOR},
		levelCount = 1,
		layerCount = 1,
	}

	to_color := vk.ImageMemoryBarrier2 {
		sType               = .IMAGE_MEMORY_BARRIER_2,
		srcStageMask        = {.COLOR_ATTACHMENT_OUTPUT},
		srcAccessMask       = {},
		dstStageMask        = {.COLOR_ATTACHMENT_OUTPUT},
		dstAccessMask       = {.COLOR_ATTACHMENT_WRITE},
		oldLayout           = .UNDEFINED,
		newLayout           = .COLOR_ATTACHMENT_OPTIMAL,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image               = slot.image,
		subresourceRange    = color_range,
	}
	dep_to_color := vk.DependencyInfo {
		sType                   = .DEPENDENCY_INFO,
		imageMemoryBarrierCount = 1,
		pImageMemoryBarriers    = &to_color,
	}
	vk.CmdPipelineBarrier2(cmd, &dep_to_color)

	color_att := vk.RenderingAttachmentInfo {
		sType = .RENDERING_ATTACHMENT_INFO,
		imageView = slot.view,
		imageLayout = .COLOR_ATTACHMENT_OPTIMAL,
		loadOp = .CLEAR,
		storeOp = .STORE,
		clearValue = vk.ClearValue {
			color = vk.ClearColorValue{float32 = r.clear_color},
		},
	}
	render_info := vk.RenderingInfo {
		sType = .RENDERING_INFO,
		renderArea = vk.Rect2D {
			offset = {0, 0},
			extent = r.extent,
		},
		layerCount = 1,
		colorAttachmentCount = 1,
		pColorAttachments = &color_att,
	}
	vk.CmdBeginRendering(cmd, &render_info)
	vk.CmdBindPipeline(cmd, .GRAPHICS, r.pipeline)

	viewport := vk.Viewport {
		x        = 0,
		y        = 0,
		width    = f32(r.extent.width),
		height   = f32(r.extent.height),
		minDepth = 0.0,
		maxDepth = 1.0,
	}
	scissor := vk.Rect2D {
		offset = {0, 0},
		extent = r.extent,
	}
	vk.CmdSetViewport(cmd, 0, 1, &viewport)
	vk.CmdSetScissor(cmd, 0, 1, &scissor)

	if quad_count > 0 {
		dset := r.desc_sets[frame_idx]
		vk.CmdBindDescriptorSets(
			cmd,
			.GRAPHICS,
			r.pipeline_layout,
			0,
			1,
			&dset,
			0,
			nil,
		)
		pc := Push_Constants {
			screen_w = screen.x,
			screen_h = screen.y,
			texel_w  = 1 / f32(r.stream.font.extent.width),
			texel_h  = 1 / f32(r.stream.font.extent.height),
		}
		vk.CmdPushConstants(
			cmd,
			r.pipeline_layout,
			{.VERTEX},
			0,
			size_of(Push_Constants),
			&pc,
		)
		vk.CmdDraw(cmd, 4, quad_count, 0, 0)
	}

	vk.CmdEndRendering(cmd)

	to_present := vk.ImageMemoryBarrier2 {
		sType               = .IMAGE_MEMORY_BARRIER_2,
		srcStageMask        = {.COLOR_ATTACHMENT_OUTPUT},
		srcAccessMask       = {.COLOR_ATTACHMENT_WRITE},
		dstStageMask        = {},
		dstAccessMask       = {},
		oldLayout           = .COLOR_ATTACHMENT_OPTIMAL,
		newLayout           = .PRESENT_SRC_KHR,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image               = slot.image,
		subresourceRange    = color_range,
	}
	when ODIN_OS == .Linux {
		if r.surface == 0 {
			to_present.newLayout = .GENERAL
			to_present.srcQueueFamilyIndex = r.graphics_family
			to_present.dstQueueFamilyIndex =
				r.foreign_queue_family
		}
	}
	dep_to_present := vk.DependencyInfo {
		sType                   = .DEPENDENCY_INFO,
		imageMemoryBarrierCount = 1,
		pImageMemoryBarriers    = &to_present,
	}
	vk.CmdPipelineBarrier2(cmd, &dep_to_present)

	if res := vk.EndCommandBuffer(cmd); res != .SUCCESS {
		fmt.eprintf("vulkan: EndCommandBuffer: %v\n", res)
		return false
	}
	return true
}

@(private)
cstr_buf_to_string :: proc(buf: []u8) -> string {
	s := string(buf)
	if idx := strings.index_byte(s, 0); idx >= 0 {
		return s[:idx]
	}
	return s
}
