#+build !darwin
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
import "core:mem"
import "core:slice"
import "core:strings"
import "core:time"
import vk "vendor:vulkan"

// ==============================================================
// Embedded SPIR-V and validation
// ==============================================================

@(private = "file")
UI_VERT_SPV := #load("shaders/ui.vert.spv", []u32)

@(private = "file")
UI_FRAG_SPV := #load("shaders/ui.frag.spv", []u32)

@(private = "file")
VALIDATION_LAYER_NAME :: cstring("VK_LAYER_KHRONOS_validation")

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
	fn:               Dispatch,
	lib:              dynlib.Library,
	win:              ^platform.Window,
	instance:         vk.Instance,
	debug_messenger:  vk.DebugUtilsMessengerEXT,
	physical_device:  vk.PhysicalDevice,
	device:           vk.Device,
	graphics_queue:   vk.Queue,
	desc_layout:      vk.DescriptorSetLayout,
	desc_pool:        vk.DescriptorPool,
	steps:            Frame_Steps,
	pipeline_layout:  vk.PipelineLayout,
	pipeline:         vk.Pipeline,
	cmd_pool:         vk.CommandPool,
	stream:           Image_Stream,
	has_blocks:       bool, // Reads BC7. Without it, don't queue any.
	cache_atlas:      Cache_Atlas,
	desc_sets:        [MAX_FRAMES_IN_FLIGHT]vk.DescriptorSet,
	quad_bufs:        [MAX_FRAMES_IN_FLIGHT]Host_Buffer,
	clip_bufs:        [MAX_FRAMES_IN_FLIGHT]Host_Buffer,
	quad_cap:         int,
	clip_cap:         int,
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
	reserved, busy:   bool,
	slot:             u32,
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
- ok: `true` if Vulkan 1.3 initialized cleanly on any device.
*/
init_renderer :: proc(
	r: ^Renderer,
	win: ^platform.Window,
	atlas_w: u32,
	atlas_pixels: []u8,
) -> bool {
	library := platform.VULKAN_SOFTWARE_LIB
	when ODIN_OS == .Linux {
		// Checking the calls takes the loader.
		when ODIN_DEBUG do if start_renderer(r, win, platform.VULKAN_LOADER_LIB, atlas_w, atlas_pixels) do return true
		found: [MOST_DRIVERS]string
		for driver in find_drivers(&found) do if start_renderer(r, win, driver, atlas_w, atlas_pixels) do return true
	}
	if start_renderer(r, win, platform.VULKAN_LOADER_LIB, atlas_w, atlas_pixels) do return true
	when ODIN_OS == .Linux {
		library = beside_program(platform.software_driver)
	}
	return start_renderer(r, win, library, atlas_w, atlas_pixels)
}

// Vulkan's loader, or a driver by itself
@(private)
open_driver :: proc(library: string) -> (lib: dynlib.Library, get: vk.ProcGetInstanceProcAddr, ok: bool) {
	lib, ok = dynlib.load_library(library)
	if !ok {
		platform.say("vulkan: cannot load", library, dynlib.last_error())
		return
	}
	address: rawptr
	if agree, driver := dynlib.symbol_address(lib, "vk_icdNegotiateLoaderICDInterfaceVersion"); driver {
		// Since the fifth version a driver takes any newer Vulkan, and makes its
		// surfaces itself.
		version := u32(5)
		(cast(proc "system" (version: ^u32) -> vk.Result)agree)(&version)
		address, ok = dynlib.symbol_address(lib, "vk_icdGetInstanceProcAddr")
	} else {
		address, ok = dynlib.symbol_address(lib, "vkGetInstanceProcAddr")
	}
	if !ok do dynlib.unload_library(lib)
	return lib, vk.ProcGetInstanceProcAddr(address), ok
}

@(private = "file")
start_renderer :: proc(
	r: ^Renderer,
	win: ^platform.Window,
	library: string,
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
	// A software driver draws through what it got from the window as it made the
	// surface or the swapchain, so those belong to the window's own thread.
	defer if !ok {
		platform.run_on_window(win, r, proc(r: ^Renderer) -> bool {
			destroy_renderer(r)
			return true
		})
	}

	lib, get, opened := open_driver(library)
	if !opened do return false
	r.lib = lib
	if !load_global(&r.fn, get) do return false

	if !create_instance(r) {
		return false
	}
	load_instance(&r.fn, get, r.instance)

	if r.validation_on {
		setup_debug_messenger(r)
	}

	if !platform.run_on_window(win, r, init_surface) || !pick_physical_device(r) {
		return false
	}
	if !create_logical_device(r) {
		return false
	}
	load_device(&r.fn, r.device)
	r.fn.GetDeviceQueue(
		r.device,
		r.graphics_family,
		0,
		&r.graphics_queue,
	)

	if !platform.run_on_window(win, r, proc(r: ^Renderer) -> bool {
		width, height := platform.buffer_size(r.win)
		return create_present_ring(r, width, height)
	}) {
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
		r.fn.DeviceWaitIdle(r.device)

		for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
			destroy_host_buffer(r, &r.quad_bufs[i])
			destroy_host_buffer(r, &r.clip_bufs[i])
			if r.in_flight_fences[i] != 0 {
				r.fn.DestroyFence(
					r.device,
					r.in_flight_fences[i],
					nil,
				)
			}
		}

		destroy_images(r)
		destroy_cache_atlas(&r.cache_atlas)

		if r.desc_pool != 0 {
			r.fn.DestroyDescriptorPool(
				r.device,
				r.desc_pool,
				nil,
			)
		}
		if r.pipeline != 0 {
			r.fn.DestroyPipeline(r.device, r.pipeline, nil)
		}
		if r.pipeline_layout != 0 {
			r.fn.DestroyPipelineLayout(
				r.device,
				r.pipeline_layout,
				nil,
			)
		}
		if r.desc_layout != 0 {
			r.fn.DestroyDescriptorSetLayout(
				r.device,
				r.desc_layout,
				nil,
			)
		}
		if r.cmd_pool != 0 {
			r.fn.DestroyCommandPool(r.device, r.cmd_pool, nil)
		}

		destroy_present_ring(r)
		r.fn.DestroyDevice(r.device, nil)
	}

	destroy_surface(r)
	if r.instance != nil {
		if r.debug_messenger != 0 &&
		   r.fn.DestroyDebugUtilsMessengerEXT != nil {
			r.fn.DestroyDebugUtilsMessengerEXT(
				r.instance,
				r.debug_messenger,
				nil,
			)
		}
		r.fn.DestroyInstance(r.instance, nil)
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
	when ODIN_OS == .Linux {
		if r.shared.on do return "Wayland shared memory"
	}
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
	r.fn.DeviceWaitIdle(r.device)
	return create_present_ring(r, width, height)
}

// Wait for the frame slot recorded before draw_frame. Applications
// normally let map_quads and draw_frame manage reuse themselves.
wait_frame :: #force_inline proc(
	r: ^Renderer,
	slot: u32,
	timeout: time.Duration,
) -> bool {
	return(
		r.fn.WaitForFences(
			r.device,
			1,
			&r.in_flight_fences[slot],
			true,
			u64(timeout),
		) ==
		.SUCCESS \
	)
}

// Multiplexed windows reserve both a completed buffer and an image
// without waiting for a slower window's presentation queue. A single
// window keeps the direct path and can overlap CPU work with the GPU.
try_frame :: proc(r: ^Renderer) -> (available, ok: bool) {
	if r.reserved do return true, true
	if r.win.native.minimized || !r.ring_ready do return false, true
	fence := &r.in_flight_fences[r.frame_index]
	result := r.fn.WaitForFences(r.device, 1, fence, true, 0)
	if result == .TIMEOUT do return false, true
	if result != .SUCCESS do return false, false
	r.busy = false
	r.slot, r.reserved = acquire_present_slot(r, false)
	return r.reserved, r.reserved || r.busy || r.win.resized
}

// Borrow the mapped quad buffer only if the previous submission is done.
// A busy slot can keep rendering while the CPU builds its next frame.
map_quads :: proc(r: ^Renderer) -> []UI_Quad {
	i := r.frame_index
	if !r.ring_ready || r.quad_cap <= 0 do return nil
	if !r.reserved && !wait_frame(r, i, 0) do return nil
	return slice.from_ptr(
		cast(^UI_Quad)r.quad_bufs[i].mapped,
		r.quad_cap,
	)
}

@(private = "file")
next_capacity :: proc(current, need: int) -> int {
	capacity := max(current, 1)
	for capacity < need do capacity *= 2
	return capacity
}

@(private = "file")
grow_ui_buffers :: proc(
	r: ^Renderer,
	want_quads, want_clips: int,
	kept: []UI_Quad, // Already in this frame's buffer
) -> bool {
	r.fn.DeviceWaitIdle(r.device)
	if want_quads > r.quad_cap {
		new_cap := next_capacity(r.quad_cap, want_quads)
		bytes := vk.DeviceSize(new_cap * size_of(UI_Quad))
		fresh: [MAX_FRAMES_IN_FLIGHT]Host_Buffer
		for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
			if !create_host_buffer(
				r,
				bytes,
				{.STORAGE_BUFFER},
				&fresh[i],
			) {
				for j in 0 ..< i do destroy_host_buffer(r, &fresh[j])
				return false
			}
		}
		if kept != nil do mem.copy(fresh[r.frame_index].mapped, raw_data(kept), len(kept) * size_of(UI_Quad))
		for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
			destroy_host_buffer(r, &r.quad_bufs[i])
			r.quad_bufs[i] = fresh[i]
		}
		r.quad_cap = new_cap
		r.stream.refresh = true
	}
	if want_clips > r.clip_cap {
		new_cap := next_capacity(r.clip_cap, want_clips)
		bytes := vk.DeviceSize(new_cap * size_of(headless.Rect))
		fresh: [MAX_FRAMES_IN_FLIGHT]Host_Buffer
		for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
			if !create_host_buffer(
				r,
				bytes,
				{.STORAGE_BUFFER},
				&fresh[i],
			) {
				for j in 0 ..< i do destroy_host_buffer(r, &fresh[j])
				return false
			}
		}
		for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
			destroy_host_buffer(r, &r.clip_bufs[i])
			r.clip_bufs[i] = fresh[i]
		}
		r.clip_cap = new_cap
		r.stream.refresh = true
	}
	return true
}

// Frame fences protect command buffers, streamed images and acquisition
// semaphores. Each present semaphore follows its image until reacquired.
draw_frame :: proc(
	r: ^Renderer,
	quads: []UI_Quad,
	clips: []headless.Rect,
) -> Frame_Status {
	if r.win.native.minimized || !r.ring_ready {
		abort_cache_bakes(r)
		return .Minimized
	}
	begin_steps(r)
	defer end_steps(r)
	fi := r.frame_index
	fence := r.in_flight_fences[fi]
	quads := quads
	direct := raw_data(quads) == r.quad_bufs[fi].mapped
	// The quads of new cached pictures follow the frame's own.
	baked := len(r.cache_atlas.quads)
	if len(quads) + baked > r.quad_cap || len(clips) > r.clip_cap {
		if !grow_ui_buffers(r, len(quads) + baked, len(clips), direct ? quads : nil) {
			abort_cache_bakes(r)
			return .Error
		}
		if direct do quads = ([^]UI_Quad)(r.quad_bufs[fi].mapped)[:len(quads)]
	}
	if !direct {
		if res := r.fn.WaitForFences(
			r.device,
			1,
			&fence,
			true,
			max(u64),
		); res != .SUCCESS {
			failed("WaitForFences", res)
			abort_cache_bakes(r)
			return .Error
		}
	}

	step(r, .Fence)
	slot_idx, slot_ok := acquire_present_slot(r, true)
	if !slot_ok {
		abort_cache_bakes(r)
		if r.win.resized do return .Recreated
		return .Error
	}
	// Waiting for an implicit-sync slot can dispatch a Wayland configure.
	if r.surface == 0 && r.win.resized {
		abort_cache_bakes(r)
		return .Recreated
	}
	slot := &r.slots[slot_idx]
	if res := r.fn.ResetFences(r.device, 1, &fence);
	   res != .SUCCESS {
		failed("ResetFences", res)
		abort_cache_bakes(r)
		return .Error
	}

	quad_count := len(quads)
	step(r, .Buffer)
	if quad_count > 0 && !direct {
		mem.copy(
			r.quad_bufs[fi].mapped,
			raw_data(quads),
			quad_count * size_of(UI_Quad),
		)
	}
	if baked > 0 {
		copy(([^]UI_Quad)(r.quad_bufs[fi].mapped)[quad_count:][:baked], r.cache_atlas.quads[:])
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

	when ODIN_OS == .Linux {
		if r.shared.on do find_changes(r, quads, clips, screen)
	}
	step(r, .Copy)
	cmd := r.cmd_buffers[fi]
	if res := r.fn.ResetCommandBuffer(cmd, {});
	   res != .SUCCESS {
		failed("ResetCommandBuffer", res)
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

	step(r, .Record)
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
	when ODIN_OS == .Linux {
		if r.shared.on do submit_info.signalSemaphoreInfoCount = 0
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
	if res := r.fn.QueueSubmit2(
		r.graphics_queue,
		1,
		&submit_info,
		fence,
	); res != .SUCCESS {
		failed("QueueSubmit2", res)
		abort_cache_bakes(r)
		return .Error
	}

	step(r, .Submit)
	finish_cache_bakes(r)
	result := present_slot(r, slot_idx)
	step(r, .Present)
	r.frame_index = (fi + 1) % MAX_FRAMES_IN_FLIGHT
	return result
}

// ==============================================================
// Instance, validation, and device setup
// ==============================================================

// Build with -define:SKJAR_SLOW_FRAME=1000 to hear where the time went whenever
// handing over a frame takes longer than that, in microseconds.
@(private = "file")
SLOW_FRAME :: #config(SKJAR_SLOW_FRAME, 0)

@(private)
Frame_Step :: enum {
	Fence,  // Waiting for the frame before the last one
	Buffer, // Waiting for a picture that the desktop has finished with
	Copy,
	Record,
	Submit,
	Export, // The driver's fence as a file, on Wayland
	Import, // That file as a point in time for the desktop
	Present,
}

@(private)
Frame_Steps :: struct {
	start, last: time.Tick,
	ran:         time.Duration, // On the processor, not waiting for it
	queued:      time.Duration, // Ready to run, but waiting for it
	took:        [Frame_Step]time.Duration,
}

@(private)
step :: #force_inline proc(r: ^Renderer, s: Frame_Step) {
	when SLOW_FRAME > 0 {
		now := time.tick_now()
		r.steps.took[s] += time.tick_diff(r.steps.last, now)
		r.steps.last = now
	}
}

@(private = "file")
begin_steps :: #force_inline proc(r: ^Renderer) {
	when SLOW_FRAME > 0 {
		now := time.tick_now()
		r.steps = {
			start  = now,
			last   = now,
			ran    = thread_time(),
			queued = queued_time(),
		}
	}
}

@(private = "file")
end_steps :: #force_inline proc(r: ^Renderer) {
	when SLOW_FRAME > 0 {
		us :: proc(d: time.Duration) -> int {return int(d / time.Microsecond)}
		s := &r.steps
		if us(time.tick_since(s.start)) < SLOW_FRAME do return
		t := &s.took
		platform.say(
			"Slow frame:", us(time.tick_since(s.start)), "us, of which running", us(thread_time() - s.ran), "and waiting for the processor", us(queued_time() - s.queued),
			"| fence", us(t[.Fence]), "buffer", us(t[.Buffer]), "copy", us(t[.Copy]), "record", us(t[.Record]),
			"submit", us(t[.Submit]), "export", us(t[.Export]), "import", us(t[.Import]), "present", us(t[.Present]),
		)
	}
}

@(private = "file")
create_instance :: proc(r: ^Renderer) -> bool {
	api_ver: u32 = vk.API_VERSION_1_0
	if r.fn.EnumerateInstanceVersion != nil {
		r.fn.EnumerateInstanceVersion(&api_ver)
	}
	if api_ver < vk.API_VERSION_1_3 {
		platform.say("vulkan: need version 1.3, and the minor version here is", int(vk.API_VERSION_MINOR(api_ver)))
		return false
	}

	exts: [3]cstring
	ext_count := u32(0)
	when ODIN_OS == .Windows {
		exts[0] = vk.KHR_SURFACE_EXTENSION_NAME
		exts[1] = vk.KHR_WIN32_SURFACE_EXTENSION_NAME
		ext_count = 2
	} else {
		if r.win.native.x11.open && has_instance_extension(r, vk.KHR_XCB_SURFACE_EXTENSION_NAME) {
			exts[0] = vk.KHR_SURFACE_EXTENSION_NAME
			exts[1] = vk.KHR_XCB_SURFACE_EXTENSION_NAME
			ext_count = 2
		}
	}

	layers := [1]cstring{VALIDATION_LAYER_NAME}
	layer_count := u32(0)

	when ODIN_DEBUG {
		if has_instance_layer(r, VALIDATION_LAYER_NAME) &&
		   has_instance_extension(
			   r,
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

	if res := r.fn.CreateInstance(
		&create_info,
		nil,
		&r.instance,
	); res != .SUCCESS {
		failed("CreateInstance", res)
		return false
	}
	return true
}

@(private = "file")
has_instance_layer :: proc(
	r: ^Renderer,
	name: cstring,
) -> bool {
	count: u32
	// A driver by itself has no layers.
	if r.fn.EnumerateInstanceLayerProperties == nil do return false
	if r.fn.EnumerateInstanceLayerProperties(&count, nil) !=
		   .SUCCESS ||
	   count == 0 {
		return false
	}
	props := make([]vk.LayerProperties, count, context.temp_allocator)
	if r.fn.EnumerateInstanceLayerProperties(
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
has_instance_extension :: proc(
	r: ^Renderer,
	name: cstring,
) -> bool {
	count: u32
	if r.fn.EnumerateInstanceExtensionProperties(
		   nil,
		   &count,
		   nil,
	   ) !=
		   .SUCCESS ||
	   count == 0 {
		return false
	}
	props := make([]vk.ExtensionProperties, count, context.temp_allocator)
	if r.fn.EnumerateInstanceExtensionProperties(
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
	if r.fn.CreateDebugUtilsMessengerEXT == nil {
		return
	}
	info := make_debug_messenger_info(r)
	_ = r.fn.CreateDebugUtilsMessengerEXT(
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
		platform.say("vulkan", tag, string(data.pMessage))
	}
	return false
}

@(private)
failed :: proc(call: string, res: vk.Result) {
	why := ""
	#partial switch res {
	case .ERROR_OUT_OF_HOST_MEMORY:    why = "out of memory"
	case .ERROR_OUT_OF_DEVICE_MEMORY:  why = "out of graphics memory"
	case .ERROR_INITIALIZATION_FAILED: why = "initialization failed"
	case .ERROR_DEVICE_LOST:           why = "device lost"
	case .ERROR_EXTENSION_NOT_PRESENT: why = "extension not present"
	case .ERROR_FEATURE_NOT_PRESENT:   why = "feature not present"
	case .ERROR_INCOMPATIBLE_DRIVER:   why = "incompatible driver"
	case .ERROR_SURFACE_LOST_KHR:      why = "surface lost"
	}
	platform.say("vulkan:", call, int(res), why)
}

@(private)
card_score :: proc(type: vk.PhysicalDeviceType) -> int {
	switch type {
	case .DISCRETE_GPU:
		return 100
	case .INTEGRATED_GPU:
		return 50
	case .VIRTUAL_GPU, .OTHER:
		return 10
	case .CPU:
	}
	return 0 // Software rendering, only when there is no usable GPU
}

@(private = "file")
pick_physical_device :: proc(r: ^Renderer) -> bool {
	count: u32
	if r.fn.EnumeratePhysicalDevices(r.instance, &count, nil) !=
		   .SUCCESS ||
	   count == 0 {
		platform.say("vulkan: no physical devices found")
		return false
	}

	devs := make([]vk.PhysicalDevice, count, context.temp_allocator)
	if r.fn.EnumeratePhysicalDevices(
		   r.instance,
		   &count,
		   raw_data(devs),
	   ) !=
	   .SUCCESS {
		platform.say("vulkan: EnumeratePhysicalDevices failed")
		return false
	}

	best_score := -1
	best_dev: vk.PhysicalDevice
	best_gfx := u32(0)
	best_foreign := false
	best_explicit := false
	best_plain := false
	best_props: vk.PhysicalDeviceProperties

	for dev in devs {
		props: vk.PhysicalDeviceProperties
		r.fn.GetPhysicalDeviceProperties(dev, &props)

		if props.apiVersion < vk.API_VERSION_1_3 {
			continue
		}

		has_foreign, can_explicit, plain := false, false, false
		if r.surface != 0 {
			if !supports_swapchain(r, dev) do continue
		} else {
			when ODIN_OS == .Linux {
				supported: bool
				supported, has_foreign =
					check_dmabuf_extensions(r, dev)
				plain = !supported || r.win.native.dmabuf_id == 0
				can_explicit =
					!plain &&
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
		r.fn.GetPhysicalDeviceFeatures2(dev, &feats2)
		if !feats13.dynamicRendering ||
		   !feats13.synchronization2 {
			continue
		}

		gfx, qok := find_graphics_queue_family(r, dev)
		if !qok {
			continue
		}

		score := card_score(props.deviceType)
		if can_explicit {
			score += 5
		}

		if score > best_score {
			best_score = score
			best_dev = dev
			best_gfx = gfx
			best_foreign = has_foreign
			best_explicit = can_explicit
			best_plain = plain
			best_props = props
		}
	}

	if best_score < 0 {
		platform.say("vulkan: no Vulkan 1.3 device with display support found")
		return false
	}

	r.physical_device = best_dev
	r.graphics_family = best_gfx
	when ODIN_OS == .Linux {
		r.has_foreign_queue = best_foreign
		r.shared.on = best_plain
		r.shared.can_import = r.surface == 0 && has_extension(r, best_dev, vk.EXT_EXTERNAL_MEMORY_HOST_EXTENSION_NAME)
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
	r.fn.GetPhysicalDeviceQueueFamilyProperties(
		dev,
		&count,
		nil,
	)
	if count == 0 {
		return 0, false
	}

	fams := make([]vk.QueueFamilyProperties, count, context.temp_allocator)
	r.fn.GetPhysicalDeviceQueueFamilyProperties(
		dev,
		&count,
		raw_data(fams),
	)

	for i in 0 ..< count {
		if .GRAPHICS in fams[i].queueFlags {
			if r.surface != 0 {
				supported: b32
				if r.fn.GetPhysicalDeviceSurfaceSupportKHR(dev, i, r.surface, &supported) != .SUCCESS || !supported do continue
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

	dev_exts: [6]cstring
	ext_count: u32
	if r.surface != 0 {
		dev_exts[0], ext_count =
			vk.KHR_SWAPCHAIN_EXTENSION_NAME, 1
	} else {
		when ODIN_OS == .Linux {
			if !r.shared.on {
				dev_exts = {
					vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
					vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
					vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME,
					vk.KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME,
					vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME,
					"",
				}
				ext_count = u32(5 if r.has_foreign_queue else 4)
			}
			if r.shared.can_import {
				dev_exts[ext_count] = vk.EXT_EXTERNAL_MEMORY_HOST_EXTENSION_NAME
				ext_count += 1
			}
		}
	}

	feats13 := vk.PhysicalDeviceVulkan13Features {
		sType            = .PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
		synchronization2 = true,
		dynamicRendering = true,
	}
	// Every desktop driver reads BC7, but the standard leaves it optional.
	available: vk.PhysicalDeviceFeatures2 = {sType = .PHYSICAL_DEVICE_FEATURES_2}
	r.fn.GetPhysicalDeviceFeatures2(r.physical_device, &available)
	r.has_blocks = bool(available.features.textureCompressionBC)
	wanted := vk.PhysicalDeviceFeatures{textureCompressionBC = available.features.textureCompressionBC}
	info := vk.DeviceCreateInfo {
		sType                   = .DEVICE_CREATE_INFO,
		pNext                   = &feats13,
		queueCreateInfoCount    = 1,
		pQueueCreateInfos       = &queue_info,
		enabledExtensionCount   = ext_count,
		ppEnabledExtensionNames = raw_data(dev_exts[:]),
		pEnabledFeatures        = &wanted,
	}
	if res := r.fn.CreateDevice(
		r.physical_device,
		&info,
		nil,
		&r.device,
	); res != .SUCCESS {
		failed("CreateDevice", res)
		return false
	}
	return true
}

// ==============================================================
// Memory, host buffers, font atlas, and descriptors
// ==============================================================

@(private)
find_memory_type :: proc(
	r: ^Renderer,
	type_bits: u32,
	required: vk.MemoryPropertyFlags,
	preferred: vk.MemoryPropertyFlags = {},
) -> (
	idx: u32,
	ok: bool,
) {
	props: vk.PhysicalDeviceMemoryProperties
	r.fn.GetPhysicalDeviceMemoryProperties(
		r.physical_device,
		&props,
	)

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
	if res := r.fn.CreateBuffer(
		r.device,
		&buf_info,
		nil,
		&out.buffer,
	); res != .SUCCESS {
		failed("CreateBuffer", res)
		return false
	}

	reqs: vk.MemoryRequirements
	r.fn.GetBufferMemoryRequirements(
		r.device,
		out.buffer,
		&reqs,
	)

	mem_type, mok := find_memory_type(
		r,
		reqs.memoryTypeBits,
		{.HOST_VISIBLE, .HOST_COHERENT},
		{.DEVICE_LOCAL},
	)
	if !mok {
		platform.say("vulkan: no host-visible coherent memory")
		return false
	}

	alloc_info := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		allocationSize  = reqs.size,
		memoryTypeIndex = mem_type,
	}
	if res := r.fn.AllocateMemory(
		r.device,
		&alloc_info,
		nil,
		&out.memory,
	); res != .SUCCESS {
		failed("AllocateMemory", res)
		return false
	}

	if res := r.fn.BindBufferMemory(
		r.device,
		out.buffer,
		out.memory,
		0,
	); res != .SUCCESS {
		failed("BindBufferMemory", res)
		return false
	}

	if res := r.fn.MapMemory(
		r.device,
		out.memory,
		0,
		size,
		{},
		&out.mapped,
	); res != .SUCCESS {
		failed("MapMemory", res)
		return false
	}

	out.size = size
	return true
}

@(private)
destroy_host_buffer :: proc(r: ^Renderer, hb: ^Host_Buffer) {
	dev := r.device
	if hb.mapped != nil && hb.memory != 0 {
		r.fn.UnmapMemory(dev, hb.memory)
		hb.mapped = nil
	}
	if hb.buffer != 0 {
		r.fn.DestroyBuffer(dev, hb.buffer, nil)
		hb.buffer = 0
	}
	if hb.memory != 0 {
		r.fn.FreeMemory(dev, hb.memory, nil)
		hb.memory = 0
	}
	hb.size = 0
}

@(private = "file")
create_ui_buffers_and_descriptors :: proc(
	r: ^Renderer,
) -> bool {
	r.quad_cap = MAX_UI_QUADS
	r.clip_cap = MAX_CLIP_RECTS
	quad_bytes := vk.DeviceSize(
		r.quad_cap * size_of(UI_Quad),
	)
	clip_bytes := vk.DeviceSize(
		r.clip_cap * size_of(headless.Rect),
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

	bindings := [6]vk.DescriptorSetLayoutBinding {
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
		{
			binding = 4,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			descriptorCount = 1,
			stageFlags = {.FRAGMENT},
		},
		{
			binding = 5,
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
	if res := r.fn.CreateDescriptorSetLayout(
		r.device,
		&dsl_info,
		nil,
		&r.desc_layout,
	); res != .SUCCESS {
		failed("CreateDescriptorSetLayout", res)
		return false
	}

	pool_sizes := [2]vk.DescriptorPoolSize {
		{
			type = .STORAGE_BUFFER,
			descriptorCount = 4 * MAX_FRAMES_IN_FLIGHT,
		},
		{
			type = .COMBINED_IMAGE_SAMPLER,
			descriptorCount = 8 * MAX_FRAMES_IN_FLIGHT,
		},
	}
	pool_info := vk.DescriptorPoolCreateInfo {
		sType         = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets       = 2 * MAX_FRAMES_IN_FLIGHT,
		poolSizeCount = len(pool_sizes),
		pPoolSizes    = raw_data(pool_sizes[:]),
	}
	if res := r.fn.CreateDescriptorPool(
		r.device,
		&pool_info,
		nil,
		&r.desc_pool,
	); res != .SUCCESS {
		failed("CreateDescriptorPool", res)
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
	if res := r.fn.AllocateDescriptorSets(
		r.device,
		&alloc_info,
		raw_data(r.desc_sets[:]),
	); res != .SUCCESS {
		failed("AllocateDescriptorSets", res)
		return false
	}
	if res := r.fn.AllocateDescriptorSets(
		r.device,
		&alloc_info,
		raw_data(r.stream.cache_desc_sets[:]),
	); res != .SUCCESS {
		failed("AllocateDescriptorSets (cache)", res)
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
	blocks := img_info
	if r.stream.blocks.view != 0 {
		blocks.sampler, blocks.imageView =
			r.stream.blocks.sampler, r.stream.blocks.view
	}
	art := img_info
	if r.stream.pictures.view != 0 {
		art.sampler, art.imageView =
			r.stream.pictures.sampler, r.stream.pictures.view
	}
	cache_img := img_info
	if r.stream.cache.view != 0 {
		cache_img.sampler, cache_img.imageView =
			r.stream.cache.sampler, r.stream.cache.view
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
	writes := [6]vk.WriteDescriptorSet {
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
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.desc_sets[i],
			dstBinding = 4,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &cache_img,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.desc_sets[i],
			dstBinding = 5,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &blocks,
		},
	}
	r.fn.UpdateDescriptorSets(
		r.device,
		len(writes),
		raw_data(writes[:]),
		0,
		nil,
	)
}

@(private = "file")
write_cache_descriptors :: proc(r: ^Renderer, i: u32) {
	img_info := vk.DescriptorImageInfo {
		sampler     = r.stream.font.sampler,
		imageView   = r.stream.font.view,
		imageLayout = .SHADER_READ_ONLY_OPTIMAL,
	}
	blocks := img_info
	if r.stream.blocks.view != 0 {
		blocks.sampler, blocks.imageView =
			r.stream.blocks.sampler, r.stream.blocks.view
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
	writes := [6]vk.WriteDescriptorSet {
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.stream.cache_desc_sets[i],
			dstBinding = 0,
			descriptorCount = 1,
			descriptorType = .STORAGE_BUFFER,
			pBufferInfo = &q_info,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.stream.cache_desc_sets[i],
			dstBinding = 1,
			descriptorCount = 1,
			descriptorType = .STORAGE_BUFFER,
			pBufferInfo = &c_info,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.stream.cache_desc_sets[i],
			descriptorCount = 1,
			dstBinding = 2,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &img_info,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.stream.cache_desc_sets[i],
			dstBinding = 3,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &art,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.stream.cache_desc_sets[i],
			dstBinding = 4,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &img_info,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = r.stream.cache_desc_sets[i],
			dstBinding = 5,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &blocks,
		},
	}
	r.fn.UpdateDescriptorSets(
		r.device,
		len(writes),
		raw_data(writes[:]),
		0,
		nil,
	)
}

@(private = "file")
create_shader_module :: proc(
	r: ^Renderer,
	words: []u32,
) -> (
	mod: vk.ShaderModule,
	ok: bool,
) {
	info := vk.ShaderModuleCreateInfo {
		sType    = .SHADER_MODULE_CREATE_INFO,
		codeSize = len(words) * size_of(u32),
		pCode    = raw_data(words),
	}
	if res := r.fn.CreateShaderModule(
		r.device,
		&info,
		nil,
		&mod,
	); res != .SUCCESS {
		failed("CreateShaderModule", res)
		return 0, false
	}
	return mod, true
}

@(private = "file")
create_ui_pipeline :: proc(r: ^Renderer) -> bool {
	vert_mod, vok := create_shader_module(r, UI_VERT_SPV)
	if !vok {
		return false
	}
	defer r.fn.DestroyShaderModule(r.device, vert_mod, nil)

	frag_mod, fok := create_shader_module(r, UI_FRAG_SPV)
	if !fok {
		return false
	}
	defer r.fn.DestroyShaderModule(r.device, frag_mod, nil)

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
	if res := r.fn.CreatePipelineLayout(
		r.device,
		&layout_info,
		nil,
		&r.pipeline_layout,
	); res != .SUCCESS {
		failed("CreatePipelineLayout", res)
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
	if res := r.fn.CreateGraphicsPipelines(
		r.device,
		0,
		1,
		&pipe_info,
		nil,
		&r.pipeline,
	); res != .SUCCESS {
		failed("CreateGraphicsPipelines", res)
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
	if res := r.fn.CreateCommandPool(
		r.device,
		&pool_info,
		nil,
		&r.cmd_pool,
	); res != .SUCCESS {
		failed("CreateCommandPool", res)
		return false
	}

	alloc_info := vk.CommandBufferAllocateInfo {
		sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool        = r.cmd_pool,
		level              = .PRIMARY,
		commandBufferCount = MAX_FRAMES_IN_FLIGHT,
	}
	if res := r.fn.AllocateCommandBuffers(
		r.device,
		&alloc_info,
		raw_data(r.cmd_buffers[:]),
	); res != .SUCCESS {
		failed("AllocateCommandBuffers", res)
		return false
	}

	fence_info := vk.FenceCreateInfo {
		sType = .FENCE_CREATE_INFO,
		flags = {.SIGNALED},
	}
	for i in 0 ..< MAX_FRAMES_IN_FLIGHT {
		if res := r.fn.CreateFence(
			r.device,
			&fence_info,
			nil,
			&r.in_flight_fences[i],
		); res != .SUCCESS {
			failed("CreateFence", res)
			return false
		}
	}
	return true
}

@(private = "file")
record_cache_bakes :: proc(
	r: ^Renderer,
	cmd: vk.CommandBuffer,
	frame_idx: u32,
	after: u32,
) {
	a := &r.cache_atlas
	if a.bake_count == 0 do return
	s := &r.stream
	if s.cache_refresh[frame_idx] {
		write_cache_descriptors(r, frame_idx)
		s.cache_refresh[frame_idx] = false
	}
	color_range := vk.ImageSubresourceRange {
		aspectMask = {.COLOR},
		levelCount = 1,
		layerCount = 1,
	}
	to_attach := vk.ImageMemoryBarrier2 {
		sType               = .IMAGE_MEMORY_BARRIER_2,
		srcStageMask        = {.FRAGMENT_SHADER} if s.cache_ready else {},
		srcAccessMask       = {.SHADER_SAMPLED_READ} if s.cache_ready else {},
		dstStageMask        = {.COLOR_ATTACHMENT_OUTPUT},
		dstAccessMask       = {.COLOR_ATTACHMENT_WRITE},
		oldLayout           = .SHADER_READ_ONLY_OPTIMAL if s.cache_ready else .UNDEFINED,
		newLayout           = .COLOR_ATTACHMENT_OPTIMAL,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image               = s.cache.image,
		subresourceRange    = color_range,
	}
	dep_attach := vk.DependencyInfo {
		sType                   = .DEPENDENCY_INFO,
		imageMemoryBarrierCount = 1,
		pImageMemoryBarriers    = &to_attach,
	}
	r.fn.CmdPipelineBarrier2(cmd, &dep_attach)
	s.cache_ready = true

	dset := s.cache_desc_sets[frame_idx]
	texel_w := 1 / f32(s.font.extent.width)
	texel_h := 1 / f32(s.font.extent.height)
	for &b in a.bakes[:a.bake_count] {
		att := vk.RenderingAttachmentInfo {
			sType       = .RENDERING_ATTACHMENT_INFO,
			imageView   = s.cache.view,
			imageLayout = .COLOR_ATTACHMENT_OPTIMAL,
			loadOp      = .CLEAR,
			storeOp     = .STORE,
			clearValue  = vk.ClearValue{color = vk.ClearColorValue{float32 = {0, 0, 0, 0}}},
		}
		info := vk.RenderingInfo {
			sType                = .RENDERING_INFO,
			renderArea           = {offset = {b.x, b.y}, extent = {u32(b.w), u32(b.h)}},
			layerCount           = 1,
			colorAttachmentCount = 1,
			pColorAttachments    = &att,
		}
		r.fn.CmdBeginRendering(cmd, &info)
		r.fn.CmdBindPipeline(cmd, .GRAPHICS, r.pipeline)
		r.fn.CmdBindDescriptorSets(cmd, .GRAPHICS, r.pipeline_layout, 0, 1, &dset, 0, nil)
		vp := vk.Viewport {
			x        = f32(b.x),
			y        = f32(b.y),
			width    = f32(b.w),
			height   = f32(b.h),
			minDepth = 0,
			maxDepth = 1,
		}
		sc := vk.Rect2D {
			offset = {b.x, b.y},
			extent = {u32(b.w), u32(b.h)},
		}
		r.fn.CmdSetViewport(cmd, 0, 1, &vp)
		r.fn.CmdSetScissor(cmd, 0, 1, &sc)
		pc := Push_Constants {
			screen_w = b.logical_size.x,
			screen_h = b.logical_size.y,
			texel_w  = texel_w,
			texel_h  = texel_h,
			origin_x = b.origin.x,
			origin_y = b.origin.y,
		}
		r.fn.CmdPushConstants(cmd, r.pipeline_layout, {.VERTEX}, 0, size_of(Push_Constants), &pc)
		r.fn.CmdDraw(cmd, 4, b.count, 0, after + b.first)
		r.fn.CmdEndRendering(cmd)
	}

	to_sample := vk.ImageMemoryBarrier2 {
		sType               = .IMAGE_MEMORY_BARRIER_2,
		srcStageMask        = {.COLOR_ATTACHMENT_OUTPUT},
		srcAccessMask       = {.COLOR_ATTACHMENT_WRITE},
		dstStageMask        = {.FRAGMENT_SHADER},
		dstAccessMask       = {.SHADER_SAMPLED_READ},
		oldLayout           = .COLOR_ATTACHMENT_OPTIMAL,
		newLayout           = .SHADER_READ_ONLY_OPTIMAL,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image               = s.cache.image,
		subresourceRange    = color_range,
	}
	dep_sample := vk.DependencyInfo {
		sType                   = .DEPENDENCY_INFO,
		imageMemoryBarrierCount = 1,
		pImageMemoryBarriers    = &to_sample,
	}
	r.fn.CmdPipelineBarrier2(cmd, &dep_sample)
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
	if res := r.fn.BeginCommandBuffer(cmd, &begin_info);
	   res != .SUCCESS {
		failed("BeginCommandBuffer", res)
		return false
	}

	record_images(r, cmd, frame_idx)
	record_cache_bakes(r, cmd, frame_idx, quad_count)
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
	area := vk.Rect2D {
		extent = r.extent,
	}
	when ODIN_OS == .Linux {
		if r.shared.on {
			to_color.srcStageMask = {.COPY}
			if r.shared.kept do to_color.oldLayout = .TRANSFER_SRC_OPTIMAL
			r.shared.kept = true
			c := r.shared.changed
			area = {{c.x0, c.y0}, {u32(c.x1 - c.x0), u32(c.y1 - c.y0)}}
		}
	}
	dep_to_color := vk.DependencyInfo {
		sType                   = .DEPENDENCY_INFO,
		imageMemoryBarrierCount = 1,
		pImageMemoryBarriers    = &to_color,
	}
	r.fn.CmdPipelineBarrier2(cmd, &dep_to_color)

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
		renderArea = area,
		layerCount = 1,
		colorAttachmentCount = 1,
		pColorAttachments = &color_att,
	}
	r.fn.CmdBeginRendering(cmd, &render_info)
	r.fn.CmdBindPipeline(cmd, .GRAPHICS, r.pipeline)

	viewport := vk.Viewport {
		x        = 0,
		y        = 0,
		width    = f32(r.extent.width),
		height   = f32(r.extent.height),
		minDepth = 0.0,
		maxDepth = 1.0,
	}
	r.fn.CmdSetViewport(cmd, 0, 1, &viewport)
	r.fn.CmdSetScissor(cmd, 0, 1, &area)

	if quad_count > 0 {
		dset := r.desc_sets[frame_idx]
		r.fn.CmdBindDescriptorSets(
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
		r.fn.CmdPushConstants(
			cmd,
			r.pipeline_layout,
			{.VERTEX},
			0,
			size_of(Push_Constants),
			&pc,
		)
		r.fn.CmdDraw(cmd, 4, quad_count, 0, 0)
	}

	r.fn.CmdEndRendering(cmd)

	when ODIN_OS == .Linux {
		if r.shared.on {
			record_shared_copy(r, cmd, slot_idx)
			return end_commands(r, cmd)
		}
	}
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
	r.fn.CmdPipelineBarrier2(cmd, &dep_to_present)
	return end_commands(r, cmd)
}

@(private = "file")
end_commands :: proc(r: ^Renderer, cmd: vk.CommandBuffer) -> bool {
	if res := r.fn.EndCommandBuffer(cmd); res != .SUCCESS {
		failed("EndCommandBuffer", res)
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
