#+private
package gpu

import "../headless"
import "../platform"
import "core:math"
import vk "vendor:vulkan"

/*
Pictures in ordinary memory, for a driver that has no GPU buffers to give, as
in software, or a desktop that takes none. One image holds what the window
shows. Each frame draws only what has changed there, and copies to the next
buffer what that one has missed.
*/
Shared_State :: struct {
	on:         bool,
	can_import: bool, // The driver can write into memory that it hasn't made
	drawn:      bool, // `shown` is the last frame
	kept:       bool, // The image has it
	image:      vk.Image,
	memory:     vk.DeviceMemory,
	view:       vk.ImageView,
	pixels:     []u8, // All the buffers, which the desktop reads as well
	target:     Host_Buffer, // The same memory to the driver, or its own
	missed:     [RING_BUFFERS]Area,
	changed:    Area,
	shown:      [dynamic]Shown_Quad,
	screen:     [2]f32,
	clear:      [4]f32,
}

// In pixels, up to but not including the second corner
Area :: struct {
	x0, y0, x1, y1: i32,
}

Shown_Quad :: struct {
	quad: UI_Quad, // Its clip_index is 0, since `clip` says where that is
	clip: headless.Rect,
}

both :: proc(a, b: Area) -> Area {
	if a.x0 >= a.x1 || a.y0 >= a.y1 do return b
	if b.x0 >= b.x1 || b.y0 >= b.y1 do return a
	return {min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1)}
}

has_extension :: proc(r: ^Renderer, dev: vk.PhysicalDevice, wanted: cstring) -> bool {
	count: u32
	if r.fn.EnumerateDeviceExtensionProperties(dev, nil, &count, nil) != .SUCCESS do return false
	list := make([]vk.ExtensionProperties, count, context.temp_allocator)
	if r.fn.EnumerateDeviceExtensionProperties(dev, nil, &count, raw_data(list)) != .SUCCESS do return false
	for &it in list do if cstr_buf_to_string(it.extensionName[:]) == string(wanted) do return true
	return false
}

destroy_shared_ring :: proc(r: ^Renderer) {
	s := &r.shared
	ids: [RING_BUFFERS]u32
	for &slot, i in r.buffers {
		ids[i] = slot.wl_buffer_id
		slot = {
			dmabuf_fd = -1,
		}
	}
	if s.view != 0 do r.fn.DestroyImageView(r.device, s.view, nil)
	if s.image != 0 do r.fn.DestroyImage(r.device, s.image, nil)
	if s.memory != 0 do r.fn.FreeMemory(r.device, s.memory, nil)
	destroy_host_buffer(r, &s.target)
	platform.destroy_shared_buffers(r.win, s.pixels, ids[:])
	delete(s.shown)
	s^ = {
		on         = s.on,
		can_import = s.can_import,
	}
	r.ring_ready, r.ring_cursor = false, 0
}

create_shared_ring :: proc(r: ^Renderer, width, height: u32) -> (ok: bool) {
	if width == 0 || height == 0 do return true
	destroy_shared_ring(r)
	defer if !ok do destroy_shared_ring(r)
	s := &r.shared
	ids: [RING_BUFFERS]u32
	s.pixels = platform.create_shared_buffers(r.win, width, height, ids[:]) or_return
	for id, i in ids do r.buffers[i].wl_buffer_id = id
	if !(s.can_import && import_pixels(r)) {
		destroy_host_buffer(r, &s.target)
		if !create_host_buffer(r, vk.DeviceSize(len(s.pixels)), {.TRANSFER_DST}, &s.target) do return
	}

	info := vk.ImageCreateInfo {
		sType         = .IMAGE_CREATE_INFO,
		imageType     = .D2,
		format        = r.color_format,
		extent        = {width, height, 1},
		mipLevels     = 1,
		arrayLayers   = 1,
		samples       = {._1},
		tiling        = .OPTIMAL,
		usage         = {.COLOR_ATTACHMENT, .TRANSFER_SRC},
		sharingMode   = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	res := r.fn.CreateImage(r.device, &info, nil, &s.image)
	if res == .SUCCESS {
		needs: vk.MemoryRequirements
		r.fn.GetImageMemoryRequirements(r.device, s.image, &needs)
		kind := find_memory_type(r, needs.memoryTypeBits, {.DEVICE_LOCAL}) or_return
		allocate := vk.MemoryAllocateInfo {
			sType           = .MEMORY_ALLOCATE_INFO,
			allocationSize  = needs.size,
			memoryTypeIndex = kind,
		}
		res = r.fn.AllocateMemory(r.device, &allocate, nil, &s.memory)
	}
	if res == .SUCCESS do res = r.fn.BindImageMemory(r.device, s.image, s.memory, 0)
	if res == .SUCCESS {
		view := vk.ImageViewCreateInfo {
			sType = .IMAGE_VIEW_CREATE_INFO,
			image = s.image,
			viewType = .D2,
			format = r.color_format,
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		res = r.fn.CreateImageView(r.device, &view, nil, &s.view)
	}
	if res != .SUCCESS {
		failed("the picture in ordinary memory", res)
		return
	}
	for &slot in r.buffers do slot.image, slot.view = s.image, s.view
	r.extent = {width, height}
	r.ring_ready = true
	return true
}

// Let the driver write straight into the memory that the desktop reads.
@(private = "file")
import_pixels :: proc(r: ^Renderer) -> bool {
	s := &r.shared
	outside := vk.ExternalMemoryBufferCreateInfo {
		sType       = .EXTERNAL_MEMORY_BUFFER_CREATE_INFO,
		handleTypes = {.HOST_ALLOCATION_EXT},
	}
	info := vk.BufferCreateInfo {
		sType       = .BUFFER_CREATE_INFO,
		pNext       = &outside,
		size        = vk.DeviceSize(len(s.pixels)),
		usage       = {.TRANSFER_DST},
		sharingMode = .EXCLUSIVE,
	}
	if r.fn.CreateBuffer(r.device, &info, nil, &s.target.buffer) != .SUCCESS do return false
	needs: vk.MemoryRequirements
	r.fn.GetBufferMemoryRequirements(r.device, s.target.buffer, &needs)
	host := vk.MemoryHostPointerPropertiesEXT {
		sType = .MEMORY_HOST_POINTER_PROPERTIES_EXT,
	}
	if r.fn.GetMemoryHostPointerPropertiesEXT(r.device, {.HOST_ALLOCATION_EXT}, raw_data(s.pixels), &host) != .SUCCESS do return false
	kind := find_memory_type(r, needs.memoryTypeBits & host.memoryTypeBits, {}) or_return
	from := vk.ImportMemoryHostPointerInfoEXT {
		sType        = .IMPORT_MEMORY_HOST_POINTER_INFO_EXT,
		handleType   = {.HOST_ALLOCATION_EXT},
		pHostPointer = raw_data(s.pixels),
	}
	allocate := vk.MemoryAllocateInfo {
		sType           = .MEMORY_ALLOCATE_INFO,
		pNext           = &from,
		allocationSize  = vk.DeviceSize(len(s.pixels)),
		memoryTypeIndex = kind,
	}
	return needs.size <= allocate.allocationSize &&
	       r.fn.AllocateMemory(r.device, &allocate, nil, &s.target.memory) == .SUCCESS &&
	       r.fn.BindBufferMemory(r.device, s.target.buffer, s.target.memory, 0) == .SUCCESS
}

// --- What has changed -------------------------------------------

// Compare with the last frame, and remember this one. New pictures in the
// textures can change what a quad shows, so then everything counts.
find_changes :: proc(r: ^Renderer, quads: []UI_Quad, clips: []headless.Rect, screen: [2]f32) {
	s := &r.shared
	all := !s.drawn || s.screen != screen || s.clear != r.clear_color || r.win.native.x11.exposed
	r.win.native.x11.exposed = false
	all |= r.stream.count + r.stream.block_count > 0 || r.stream.next.texture.image != 0 || r.cache_atlas.bake_count > 0
	s.screen, s.clear, s.drawn = screen, r.clear_color, true

	scale := [2]f32{f32(r.extent.width), f32(r.extent.height)} / screen
	area: Area
	before := len(s.shown)
	shorter := min(before, len(quads))
	head := 0
	for head < shorter && s.shown[head] == shown_quad(quads[head], clips) do head += 1
	tail := 0
	for tail < shorter - head && s.shown[before - 1 - tail] == shown_quad(quads[len(quads) - 1 - tail], clips) do tail += 1

	in_place := before == len(quads)
	if !in_place {
		for it in s.shown[head:before - tail] do area = both(area, quad_area(it, scale))
		if before < len(quads) {
			resize(&s.shown, len(quads))
			copy(s.shown[len(quads) - tail:], s.shown[before - tail:before])
		} else {
			copy(s.shown[len(quads) - tail:], s.shown[before - tail:])
			resize(&s.shown, len(quads))
		}
	}
	for q, i in quads[head:len(quads) - tail] {
		now, at := shown_quad(q, clips), &s.shown[head + i]
		if in_place {
			if at^ == now do continue
			area = both(area, quad_area(at^, scale))
		}
		area = both(area, quad_area(now, scale))
		at^ = now
	}

	w, h := i32(r.extent.width), i32(r.extent.height)
	if all do area = {0, 0, w, h}
	// Vulkan wants an area to draw in even when nothing has changed.
	area.x0, area.y0 = clamp(area.x0, 0, w - 1), clamp(area.y0, 0, h - 1)
	area.x1, area.y1 = clamp(area.x1, area.x0 + 1, w), clamp(area.y1, area.y0 + 1, h)
	s.changed = area
	for &missed in s.missed do missed = both(missed, area)
}

@(private = "file")
shown_quad :: proc(q: UI_Quad, clips: []headless.Rect) -> (it: Shown_Quad) {
	it.quad = q
	if int(q.clip_index) < len(clips) do it.clip = clips[q.clip_index]
	it.quad.clip_index = 0
	return
}

@(private = "file")
quad_area :: proc(it: Shown_Quad, scale: [2]f32) -> Area {
	ROTATED :: 32
	q := it.quad
	low, size := q.rect.xy, q.rect.zw
	if q.flags & ROTATED != 0 {
		// With room for the soft edge of a thin line
		x, y := abs(q.axis.x), abs(q.axis.y)
		around := [2]f32{x * size.x + y * size.y, y * size.x + x * size.y} + 2
		low += (size - around) / 2
		size = around
	}
	high := low + size
	low = {max(low.x, it.clip.x), max(low.y, it.clip.y)} * scale
	high = {min(high.x, it.clip.x + it.clip.w), min(high.y, it.clip.y + it.clip.h)} * scale
	if high.x <= low.x || high.y <= low.y do return {}
	return {i32(math.floor(low.x)), i32(math.floor(low.y)), i32(math.ceil(high.x)), i32(math.ceil(high.y))}
}

// --- To the desktop ---------------------------------------------

// The image has just been drawn. Copy what this buffer hasn't got yet.
record_shared_copy :: proc(r: ^Renderer, cmd: vk.CommandBuffer, index: u32) {
	s := &r.shared
	area := s.missed[index]
	from := vk.ImageMemoryBarrier2 {
		sType               = .IMAGE_MEMORY_BARRIER_2,
		srcStageMask        = {.COLOR_ATTACHMENT_OUTPUT},
		srcAccessMask       = {.COLOR_ATTACHMENT_WRITE},
		dstStageMask        = {.COPY},
		dstAccessMask       = {.TRANSFER_READ},
		oldLayout           = .COLOR_ATTACHMENT_OPTIMAL,
		newLayout           = .TRANSFER_SRC_OPTIMAL,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image               = s.image,
		subresourceRange    = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
	}
	wait := vk.DependencyInfo {
		sType                   = .DEPENDENCY_INFO,
		imageMemoryBarrierCount = 1,
		pImageMemoryBarriers    = &from,
	}
	r.fn.CmdPipelineBarrier2(cmd, &wait)
	region := vk.BufferImageCopy {
		bufferOffset = vk.DeviceSize(shared_offset(r, index, area.x0, area.y0)),
		bufferRowLength = r.extent.width,
		imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
		imageOffset = {area.x0, area.y0, 0},
		imageExtent = {u32(area.x1 - area.x0), u32(area.y1 - area.y0), 1},
	}
	r.fn.CmdCopyImageToBuffer(cmd, s.image, .TRANSFER_SRC_OPTIMAL, s.target.buffer, 1, &region)
	to := vk.MemoryBarrier2 {
		sType         = .MEMORY_BARRIER_2,
		srcStageMask  = {.COPY},
		srcAccessMask = {.TRANSFER_WRITE},
		dstStageMask  = {.HOST},
		dstAccessMask = {.HOST_READ},
	}
	seen := vk.DependencyInfo {
		sType              = .DEPENDENCY_INFO,
		memoryBarrierCount = 1,
		pMemoryBarriers    = &to,
	}
	r.fn.CmdPipelineBarrier2(cmd, &seen)
}

@(private = "file")
shared_offset :: proc(r: ^Renderer, index: u32, x, y: i32) -> int {
	return ((int(index) * int(r.extent.height) + int(y)) * int(r.extent.width) + int(x)) * 4
}

// The desktop reads the memory whenever it likes, so the picture has to be
// finished first.
present_shared :: proc(r: ^Renderer, index: u32) -> Frame_Status {
	s := &r.shared
	if res := r.fn.WaitForFences(r.device, 1, &r.in_flight_fences[r.frame_index], true, max(u64)); res != .SUCCESS {
		failed("WaitForFences", res)
		return .Error
	}
	if own := ([^]u8)(s.target.mapped); own != nil {
		area := s.missed[index]
		row := int(area.x1 - area.x0) * 4
		for y in area.y0 ..< area.y1 {
			at := shared_offset(r, index, area.x0, y)
			copy(s.pixels[at:][:row], own[at:][:row])
		}
	}
	s.missed[index] = {}
	a := s.changed
	changed := [4]u32{u32(a.x0), u32(a.y0), u32(a.x1 - a.x0), u32(a.y1 - a.y0)}
	id := r.buffers[index].wl_buffer_id
	return platform.present_dmabuf(r.win, id, r.extent.width, r.extent.height, 0, 0, 0, 0, changed) ? .Presented : .Error
}
