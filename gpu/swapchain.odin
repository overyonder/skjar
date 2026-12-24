#+build !darwin
#+private
package gpu

import "../platform"
import "core:fmt"
import vk "vendor:vulkan"

// X11 and Windows present via Vulkan. Wayland owns its images and
// hands them directly to the compositor, without a VkSurfaceKHR.
Swapchain_State :: struct {
	surface:    vk.SurfaceKHR,
	swapchain:  vk.SwapchainKHR,
	slots:      []Present_Slot,
	slot_store: [16]Present_Slot,
	acquired:   [MAX_FRAMES_IN_FLIGHT]vk.Semaphore,
	suboptimal: bool,
}

destroy_surface :: proc(r: ^Renderer) {
	if r.surface != 0 do r.fn.DestroySurfaceKHR(r.instance, r.surface, nil)
	when ODIN_OS == .Linux {
		close_xcb(r)
		close_drm(r)
	}
}

supports_swapchain :: proc(
	r: ^Renderer,
	dev: vk.PhysicalDevice,
) -> bool {
	n: u32
	if r.fn.EnumerateDeviceExtensionProperties(dev, nil, &n, nil) != .SUCCESS || n == 0 do return false
	extensions := make([]vk.ExtensionProperties, n, context.temp_allocator)
	if r.fn.EnumerateDeviceExtensionProperties(dev, nil, &n, raw_data(extensions)) != .SUCCESS do return false
	for &ext in extensions[:n] {
		if cstr_buf_to_string(ext.extensionName[:]) != vk.KHR_SWAPCHAIN_EXTENSION_NAME do continue
		if r.fn.GetPhysicalDeviceSurfaceFormatsKHR(dev, r.surface, &n, nil) != .SUCCESS || n == 0 do return false
		formats := make([]vk.SurfaceFormatKHR, n, context.temp_allocator)
		if r.fn.GetPhysicalDeviceSurfaceFormatsKHR(dev, r.surface, &n, raw_data(formats)) != .SUCCESS do return false
		for f in formats[:n] {
			if f.format == r.color_format && f.colorSpace == .SRGB_NONLINEAR do return true
		}
		break
	}
	return false
}

destroy_present_ring :: proc(r: ^Renderer) {
	r.reserved = false
	when ODIN_OS == .Linux {
		if r.surface == 0 {
			if r.shared.on do destroy_shared_ring(r)
			else do destroy_dmabuf_ring(r)
			return
		}
	}
	for slot in r.slots {
		if slot.view != 0 do r.fn.DestroyImageView(r.device, slot.view, nil)
		if slot.sync_sem != 0 do r.fn.DestroySemaphore(r.device, slot.sync_sem, nil)
	}
	r.slots = nil
	for &sem in r.acquired {
		if sem != 0 do r.fn.DestroySemaphore(r.device, sem, nil)
		sem = 0
	}
	if r.swapchain != 0 do r.fn.DestroySwapchainKHR(r.device, r.swapchain, nil)
	r.swapchain = 0
	r.ring_ready, r.suboptimal = false, false
}

create_present_ring :: proc(
	r: ^Renderer,
	width, height: u32,
) -> (
	ok: bool,
) {
	when ODIN_OS == .Linux {
		if r.surface == 0 {
			if !r.shared.on && create_dmabuf_ring(r, width, height) do return true
			r.shared.on, r.explicit_sync = true, false
			return create_shared_ring(r, width, height)
		}
	}
	caps: vk.SurfaceCapabilitiesKHR
	if res := r.fn.GetPhysicalDeviceSurfaceCapabilitiesKHR(
		r.physical_device,
		r.surface,
		&caps,
	); res != .SUCCESS {
		fmt.eprintln(
			"vulkan: GetPhysicalDeviceSurfaceCapabilitiesKHR",
			res,
		)
		return false
	}
	extent := caps.currentExtent
	if extent.width == max(u32) {
		extent.width = clamp(
			width,
			caps.minImageExtent.width,
			caps.maxImageExtent.width,
		)
		extent.height = clamp(
			height,
			caps.minImageExtent.height,
			caps.maxImageExtent.height,
		)
	}
	if extent.width == 0 || extent.height == 0 {
		r.ring_ready = false
		return true
	}
	if .COLOR_ATTACHMENT not_in caps.supportedUsageFlags || .OPAQUE not_in caps.supportedCompositeAlpha do return false
	n := max(caps.minImageCount, MAX_FRAMES_IN_FLIGHT + 1)
	if caps.maxImageCount != 0 do n = min(n, caps.maxImageCount)
	create := vk.SwapchainCreateInfoKHR {
		sType            = .SWAPCHAIN_CREATE_INFO_KHR,
		surface          = r.surface,
		minImageCount    = n,
		imageFormat      = r.color_format,
		imageColorSpace  = .SRGB_NONLINEAR,
		imageExtent      = extent,
		imageArrayLayers = 1,
		imageUsage       = {.COLOR_ATTACHMENT},
		imageSharingMode = .EXCLUSIVE,
		preTransform     = caps.currentTransform,
		compositeAlpha   = {.OPAQUE},
		presentMode      = .FIFO,
		clipped          = true,
		oldSwapchain     = r.swapchain,
	}
	next: vk.SwapchainKHR
	res := r.fn.CreateSwapchainKHR(
		r.device,
		&create,
		nil,
		&next,
	)
	destroy_present_ring(r)
	if res == .ERROR_OUT_OF_DATE_KHR {
		r.win.resized, r.win.needs_redraw = true, true
		return true
	}
	if res != .SUCCESS {
		fmt.eprintln("vulkan: CreateSwapchainKHR", res)
		return false
	}
	r.swapchain, r.extent = next, extent
	defer if !ok do destroy_present_ring(r)
	if r.fn.GetSwapchainImagesKHR(r.device, next, &n, nil) != .SUCCESS || n == 0 do return false
	images := make([]vk.Image, n, context.temp_allocator)
	if r.fn.GetSwapchainImagesKHR(r.device, next, &n, raw_data(images)) != .SUCCESS do return false
	if n > len(r.slot_store) {
		fmt.eprintfln("vulkan: %d images in a swapchain are more than we can use", n)
		return false
	}
	r.slot_store = {}
	r.slots = r.slot_store[:n]
	sem_info := vk.SemaphoreCreateInfo {
		sType = .SEMAPHORE_CREATE_INFO,
	}
	for &sem in r.acquired {
		if r.fn.CreateSemaphore(r.device, &sem_info, nil, &sem) != .SUCCESS do return false
	}
	for &slot, i in r.slots {
		slot.image = images[i]
		view := vk.ImageViewCreateInfo {
			sType = .IMAGE_VIEW_CREATE_INFO,
			image = slot.image,
			viewType = .D2,
			format = r.color_format,
			subresourceRange = {
				aspectMask = {.COLOR},
				levelCount = 1,
				layerCount = 1,
			},
		}
		if r.fn.CreateImageView(r.device, &view, nil, &slot.view) != .SUCCESS do return false
		if r.fn.CreateSemaphore(r.device, &sem_info, nil, &slot.sync_sem) != .SUCCESS do return false
	}
	r.ring_ready = true
	return true
}

acquire_present_slot :: proc(
	r: ^Renderer,
	block: bool,
) -> (
	index: u32,
	ok: bool,
) {
	if r.reserved {
		r.reserved = false
		return r.slot, true
	}
	when ODIN_OS == .Linux {
		if r.surface == 0 do return acquire_dmabuf_slot(r, block)
	}
	res := r.fn.AcquireNextImageKHR(
		r.device,
		r.swapchain,
		max(u64) if block else 0,
		r.acquired[r.frame_index],
		0,
		&index,
	)
	if !block && (res == .NOT_READY || res == .TIMEOUT) {
		r.busy = true
		return 0, false
	}
	if res == .ERROR_OUT_OF_DATE_KHR {
		r.ring_ready, r.win.resized = false, true
		return 0, false
	}
	r.suboptimal = res == .SUBOPTIMAL_KHR
	if res != .SUCCESS && !r.suboptimal {
		fmt.eprintln("vulkan: AcquireNextImageKHR", res)
		return 0, false
	}
	return index, true
}

present_slot :: proc(r: ^Renderer, index: u32) -> Frame_Status {
	when ODIN_OS == .Linux {
		if r.surface == 0 do return r.shared.on ? present_shared(r, index) : present_dmabuf(r, index)
	}
	platform.show_first_picture(r.win)
	// Presentation can outlive a frame fence. Reuse the signal semaphore
	// only when the same image comes back.
	i := index
	info := vk.PresentInfoKHR {
		sType              = .PRESENT_INFO_KHR,
		waitSemaphoreCount = 1,
		pWaitSemaphores    = &r.slots[index].sync_sem,
		swapchainCount     = 1,
		pSwapchains        = &r.swapchain,
		pImageIndices      = &i,
	}
	res := r.fn.QueuePresentKHR(r.graphics_queue, &info)
	if res == .ERROR_OUT_OF_DATE_KHR ||
	   res == .SUBOPTIMAL_KHR ||
	   (res == .SUCCESS && r.suboptimal) {
		r.ring_ready, r.win.resized = false, true
		return .Recreated
	}
	if res != .SUCCESS {
		fmt.eprintln("vulkan: QueuePresentKHR", res)
		return .Error
	}
	return .Presented
}
