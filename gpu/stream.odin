#+build !darwin
package gpu

import "../platform"
import "core:mem"
import "core:thread"
import vk "vendor:vulkan"

// Each descriptor set and transfer buffer is updated only after its
// frame's fence signals. The render queue copies the next images before
// sampling them. There is no device-wide wait when a worker finishes.
Sampled_Image :: struct {
	image:   vk.Image,
	view:    vk.ImageView,
	sampler: vk.Sampler,
	memory:  vk.DeviceMemory,
	extent:  vk.Extent2D,
}

Font_Upload :: struct {
	texture: Sampled_Image,
	pixels:  Host_Buffer,
}

@(private)
Image_Stream :: struct {
	width:           u32,
	font, pictures:  Sampled_Image,
	blocks:          Sampled_Image,
	cache:           Sampled_Image,
	cache_ready:     bool,
	cache_desc_sets: [MAX_FRAMES_IN_FLIGHT]vk.DescriptorSet,
	cache_refresh:   [MAX_FRAMES_IN_FLIGHT]bool,
	next:            Font_Upload,
	retired:         [MAX_FRAMES_IN_FLIGHT]Font_Upload,
	refresh:         [MAX_FRAMES_IN_FLIGHT]bool,
	buffers:         [MAX_FRAMES_IN_FLIGHT]Host_Buffer,
	stage:           Host_Buffer,
	regions:         [64]vk.BufferImageCopy,
	count, bytes:    int, // Pictures wait at the start of `regions`,
	block_count:     int, // and blocks at its end.
	initialized:     bool,
	blocks_ready:    bool,
	freeing:         Font_Upload,
	freer:           ^thread.Thread,
}

@(private = "file")
destroy_image :: proc(r: ^Renderer, t: ^Sampled_Image) {
	r.fn.DestroySampler(r.device, t.sampler, nil)
	r.fn.DestroyImageView(r.device, t.view, nil)
	r.fn.DestroyImage(r.device, t.image, nil)
	r.fn.FreeMemory(r.device, t.memory, nil)
	t^ = {}
}

@(private = "file")
create_image :: proc(
	r: ^Renderer,
	t: ^Sampled_Image,
	width, height: u32,
	format: vk.Format,
	usage: vk.ImageUsageFlags = {.TRANSFER_DST, .SAMPLED},
	nearest := false,
) -> (
	ok: bool,
) {
	defer if !ok do destroy_image(r, t)
	t.extent = {width, height}

	img_info := vk.ImageCreateInfo {
		sType         = .IMAGE_CREATE_INFO,
		imageType     = .D2,
		format        = format,
		extent        = {width, height, 1},
		mipLevels     = 1,
		arrayLayers   = 1,
		samples       = {._1},
		tiling        = .OPTIMAL,
		usage         = usage,
		sharingMode   = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	if res := r.fn.CreateImage(
		r.device,
		&img_info,
		nil,
		&t.image,
	); res != .SUCCESS {
		failed("CreateImage (atlas)", res)
		return false
	}

	reqs: vk.MemoryRequirements
	r.fn.GetImageMemoryRequirements(r.device, t.image, &reqs)
	mem_type, mok := find_memory_type(
		r,
		reqs.memoryTypeBits,
		{.DEVICE_LOCAL},
	)
	if !mok {
		platform.say("vulkan: no device-local memory for atlas")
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
		&t.memory,
	); res != .SUCCESS {
		failed("AllocateMemory (atlas)", res)
		return false
	}
	if res := r.fn.BindImageMemory(
		r.device,
		t.image,
		t.memory,
		0,
	); res != .SUCCESS {
		failed("BindImageMemory (atlas)", res)
		return false
	}

	view_info := vk.ImageViewCreateInfo {
		sType = .IMAGE_VIEW_CREATE_INFO,
		image = t.image,
		viewType = .D2,
		format = format,
		subresourceRange = {
			aspectMask = {.COLOR},
			levelCount = 1,
			layerCount = 1,
		},
	}
	if res := r.fn.CreateImageView(
		r.device,
		&view_info,
		nil,
		&t.view,
	); res != .SUCCESS {
		failed("CreateImageView (atlas)", res)
		return false
	}

	samp_info := vk.SamplerCreateInfo {
		sType        = .SAMPLER_CREATE_INFO,
		magFilter    = (nearest || format == .R8_UNORM) ? .NEAREST : .LINEAR,
		minFilter    = nearest ? .NEAREST : .LINEAR,
		mipmapMode   = .NEAREST,
		// Allow minification of previews without selecting a mip.
		// Zero would force magFilter even when downscaling.
		maxLod       = 0.25,
		addressModeU = .CLAMP_TO_EDGE,
		addressModeV = .CLAMP_TO_EDGE,
		addressModeW = .CLAMP_TO_EDGE,
	}
	if res := r.fn.CreateSampler(
		r.device,
		&samp_info,
		nil,
		&t.sampler,
	); res != .SUCCESS {
		failed("CreateSampler (atlas)", res)
		return false
	}

	return true
}

destroy_upload :: proc(r: ^Renderer, f: ^Font_Upload) {
	if f.texture.image != 0 do destroy_image(r, &f.texture)
	destroy_host_buffer(r, &f.pixels)
	f^ = {}
}

@(private)
destroy_images :: proc(r: ^Renderer) {
	s := &r.stream
	if s.freer != nil do thread.destroy(s.freer)
	destroy_image(r, &s.font)
	destroy_image(r, &s.pictures)
	destroy_image(r, &s.blocks)
	destroy_image(r, &s.cache)
	destroy_upload(r, &s.next)
	for &retired, i in s.retired {
		destroy_upload(r, &retired)
		destroy_host_buffer(r, &s.buffers[i])
	}
	destroy_host_buffer(r, &s.stage)
	s^ = {}
}

@(private)
ensure_cache_texture :: proc(r: ^Renderer) -> bool {
	s := &r.stream
	if s.cache.image != 0 do return true
	if !create_image(
		r,
		&s.cache,
		CACHE_SIDE,
		CACHE_SIDE,
		r.color_format,
		{.COLOR_ATTACHMENT, .SAMPLED},
		nearest = true,
	) {
		return false
	}
	s.cache_ready = false
	s.refresh = true
	s.cache_refresh = true
	return true
}

// Only the immutable device handles are shared with the type worker.
// It owns both allocations up to handoff and never touches the queue.
prepare_font :: proc(
	r: ^Renderer,
	f: ^Font_Upload,
	width: u32,
	pixels: []u8,
) -> (
	ok: bool,
) {
	if width == 0 || len(pixels) == 0 || len(pixels) % int(width) != 0 do return false
	height := u32(len(pixels) / int(width))
	if !create_image(r, &f.texture, width, height, .R8_UNORM) do return false
	if !create_host_buffer(
		r,
		vk.DeviceSize(len(pixels)),
		{.TRANSFER_SRC},
		&f.pixels,
	) {
		destroy_upload(r, f)
		return false
	}
	mem.copy(f.pixels.mapped, raw_data(pixels), len(pixels))
	return true
}

accept_font :: proc(r: ^Renderer, f: ^Font_Upload) {
	destroy_upload(r, &r.stream.next)
	r.stream.next, f^ = f^, {}
}

@(private)
picture_bounds :: #force_inline proc(
	region: ^vk.BufferImageCopy,
) -> (
	x, y, w, h: int,
) {
	return int(
		region.imageOffset.x,
	), int(region.imageOffset.y), int(region.imageExtent.width), int(region.imageExtent.height)
}

// A producer keeps ownership of the source bytes. Copy only accepted
// regions, leaving remaining work on the producer for the next frame.
queue_picture :: proc(
	r: ^Renderer,
	pixels: []u8,
	x, y, w, h: int,
) -> bool {
	if !picture_fits(r, x, y, w, h) || len(pixels) != w * h * 4 do return false
	s := &r.stream
	if !stage_picture(r, &s.pictures, .R8G8B8A8_SRGB, &s.regions[s.count], pixels, x, y, w, h) do return false
	s.count += 1
	return true
}

// The same for BC7, at a byte for each pixel in blocks of 4 by 4. They have a
// texture of their own, and `blocks` can be part of a mapped file.
queue_blocks :: proc(
	r: ^Renderer,
	blocks: []u8,
	x, y, w, h: int,
) -> bool {
	s := &r.stream
	if !picture_fits(r, x, y, w, h, true) || len(blocks) != w * h do return false
	if !stage_picture(r, &s.blocks, .BC7_SRGB_BLOCK, &s.regions[len(s.regions) - 1 - s.block_count], blocks, x, y, w, h) do return false
	s.block_count += 1
	return true
}

// The first compressed picture needs a texture for all of them. A program that
// will show some can have it made while it starts, on whatever thread.
prepare_blocks :: proc(r: ^Renderer) -> bool {
	return open_sheet(r, &r.stream.blocks, .BC7_SRGB_BLOCK)
}

@(private = "file")
open_sheet :: proc(r: ^Renderer, sheet: ^Sampled_Image, format: vk.Format) -> bool {
	if sheet.image != 0 do return true
	if !create_image(r, sheet, PICTURE_SIDE, PICTURE_SIDE, format) do return false
	r.stream.refresh = true
	return true
}

@(private = "file")
stage_picture :: proc(
	r: ^Renderer,
	sheet: ^Sampled_Image,
	format: vk.Format,
	region: ^vk.BufferImageCopy,
	pixels: []u8,
	x, y, w, h: int,
) -> bool {
	s := &r.stream
	if !open_sheet(r, sheet, format) do return false
	if s.stage.buffer == 0 {
		// They take turns. Make all of them now, as each can take the driver longer
		// than a frame has.
		made := create_host_buffer(r, PICTURE_BUDGET, {.TRANSFER_SRC}, &s.stage)
		for &b in s.buffers do made = made && create_host_buffer(r, PICTURE_BUDGET, {.TRANSFER_SRC}, &b)
		if !made {
			destroy_host_buffer(r, &s.stage)
			for &b in s.buffers do destroy_host_buffer(r, &b)
			return false
		}
	}
	mem.copy(
		mem.ptr_offset((^u8)(s.stage.mapped), s.bytes),
		raw_data(pixels),
		len(pixels),
	)
	region^ = {
		bufferOffset = vk.DeviceSize(s.bytes),
		imageSubresource = {
			aspectMask = {.COLOR},
			layerCount = 1,
		},
		imageOffset = {i32(x), i32(y), 0},
		imageExtent = {u32(w), u32(h), 1},
	}
	// Blocks have to start at a multiple of their own size.
	s.bytes += (len(pixels) + 15) &~ 15
	return true
}

@(private = "file")
copy_pixels :: proc(
	r: ^Renderer,
	cmd: vk.CommandBuffer,
	image: vk.Image,
	buf: vk.Buffer,
	regions: []vk.BufferImageCopy,
	initial: bool,
) {
	barrier := vk.ImageMemoryBarrier2 {
		sType = .IMAGE_MEMORY_BARRIER_2,
		srcStageMask = {.FRAGMENT_SHADER},
		srcAccessMask = {.SHADER_SAMPLED_READ},
		dstStageMask = {.COPY},
		dstAccessMask = {.TRANSFER_WRITE},
		oldLayout = .SHADER_READ_ONLY_OPTIMAL,
		newLayout = .TRANSFER_DST_OPTIMAL,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image = image,
		subresourceRange = {
			aspectMask = {.COLOR},
			levelCount = 1,
			layerCount = 1,
		},
	}
	if initial {
		barrier.srcStageMask, barrier.srcAccessMask = {}, {}
		barrier.oldLayout = .UNDEFINED
	}
	dep := vk.DependencyInfo {
		sType                   = .DEPENDENCY_INFO,
		imageMemoryBarrierCount = 1,
		pImageMemoryBarriers    = &barrier,
	}
	r.fn.CmdPipelineBarrier2(cmd, &dep)
	r.fn.CmdCopyBufferToImage(
		cmd,
		buf,
		image,
		.TRANSFER_DST_OPTIMAL,
		u32(len(regions)),
		raw_data(regions),
	)
	barrier.srcStageMask, barrier.srcAccessMask =
		{.COPY}, {.TRANSFER_WRITE}
	barrier.dstStageMask, barrier.dstAccessMask =
		{.FRAGMENT_SHADER}, {.SHADER_SAMPLED_READ}
	barrier.oldLayout, barrier.newLayout =
		.TRANSFER_DST_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL
	r.fn.CmdPipelineBarrier2(cmd, &dep)
}

// Giving back a sheet of letters can take the driver longer than a frame has.
@(private = "file")
free_elsewhere :: proc(r: ^Renderer, f: ^Font_Upload) {
	s := &r.stream
	if s.freer != nil do thread.destroy(s.freer)
	s.freeing, f^ = f^, {}
	s.freer = thread.create_and_start_with_poly_data(r, proc(r: ^Renderer) {destroy_upload(r, &r.stream.freeing)})
	if s.freer == nil do destroy_upload(r, &s.freeing)
}

@(private)
record_images :: proc(
	r: ^Renderer,
	cmd: vk.CommandBuffer,
	i: u32,
) {
	s := &r.stream
	retired := &s.retired[i]
	if retired.texture.image != 0 do free_elsewhere(r, retired)
	if s.next.texture.image != 0 {
		retired.texture, retired.pixels = s.font, s.next.pixels
		s.font, s.next = s.next.texture, {}
		region := [1]vk.BufferImageCopy {
			{
				imageSubresource = {
					aspectMask = {.COLOR},
					layerCount = 1,
				},
				imageExtent = {
					s.font.extent.width,
					s.font.extent.height,
					1,
				},
			},
		}
		copy_pixels(
			r,
			cmd,
			s.font.image,
			retired.pixels.buffer,
			region[:],
			true,
		)
		s.refresh = true
	}
	if s.count > 0 {
		copy_pixels(
			r,
			cmd,
			s.pictures.image,
			s.stage.buffer,
			s.regions[:s.count],
			!s.initialized,
		)
		s.initialized = true
	}
	if s.block_count > 0 {
		copy_pixels(r, cmd, s.blocks.image, s.stage.buffer, s.regions[len(s.regions) - s.block_count:], !s.blocks_ready)
		s.blocks_ready = true
	}
	if s.count + s.block_count > 0 {
		s.stage, s.buffers[i] = s.buffers[i], s.stage
		s.count, s.block_count, s.bytes = 0, 0, 0
	}
	if s.refresh[i] {
		write_ui_descriptors(r, i)
		s.refresh[i] = false
		s.cache_refresh[i] = true
	}
}
