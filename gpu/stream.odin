package gpu

import "core:fmt"
import "core:mem"
import vk "vendor:vulkan"

// Each descriptor set and transfer buffer is updated only after its
// frame's fence signals. The render queue copies the next images before
// sampling them. There is no device-wide wait when a worker finishes.
PICTURE_SIDE   :: 4096
PICTURE_BUDGET :: 12 * 1024 * 1024
QUAD_FLAG_RGBA :: u32(4)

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
	width:          u32,
	font, pictures: Sampled_Image,
	next:           Font_Upload,
	retired:        [MAX_FRAMES_IN_FLIGHT]Font_Upload,
	refresh:        [MAX_FRAMES_IN_FLIGHT]bool,
	buffers:        [MAX_FRAMES_IN_FLIGHT]Host_Buffer,
	stage:          Host_Buffer,
	regions:        [64]vk.BufferImageCopy,
	count, bytes:   int,
	initialized:    bool,
}

@(private = "file")
destroy_image :: proc(r: ^Renderer, t: ^Sampled_Image) {
	vk.DestroySampler(r.device, t.sampler, nil)
	vk.DestroyImageView(r.device, t.view, nil)
	vk.DestroyImage(r.device, t.image, nil)
	vk.FreeMemory(r.device, t.memory, nil)
	t^ = {}
}

@(private = "file")
create_image :: proc(
	r: ^Renderer,
	t: ^Sampled_Image,
	width, height: u32,
	format: vk.Format,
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
		usage         = {.TRANSFER_DST, .SAMPLED},
		sharingMode   = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	if res := vk.CreateImage(
		r.device,
		&img_info,
		nil,
		&t.image,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: CreateImage (atlas): %v\n", res)
		return false
	}

	reqs: vk.MemoryRequirements
	vk.GetImageMemoryRequirements(r.device, t.image, &reqs)
	mem_type, mok := find_memory_type(
		r.physical_device,
		reqs.memoryTypeBits,
		{.DEVICE_LOCAL},
	)
	if !mok {
		fmt.eprintln("vulkan: no device-local memory for atlas")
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
		&t.memory,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: AllocateMemory (atlas): %v\n", res)
		return false
	}
	if res := vk.BindImageMemory(
		r.device,
		t.image,
		t.memory,
		0,
	); res != .SUCCESS {
		fmt.eprintf(
			"vulkan: BindImageMemory (atlas): %v\n",
			res,
		)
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
	if res := vk.CreateImageView(
		r.device,
		&view_info,
		nil,
		&t.view,
	); res != .SUCCESS {
		fmt.eprintf(
			"vulkan: CreateImageView (atlas): %v\n",
			res,
		)
		return false
	}

	samp_info := vk.SamplerCreateInfo {
		sType        = .SAMPLER_CREATE_INFO,
		magFilter    = format == .R8_UNORM ? .NEAREST : .LINEAR,
		minFilter    = .LINEAR,
		mipmapMode   = .NEAREST,
		// Allow minification of previews without selecting a mip.
		// Zero would force magFilter even when downscaling.
		maxLod       = 0.25,
		addressModeU = .CLAMP_TO_EDGE,
		addressModeV = .CLAMP_TO_EDGE,
		addressModeW = .CLAMP_TO_EDGE,
	}
	if res := vk.CreateSampler(
		r.device,
		&samp_info,
		nil,
		&t.sampler,
	); res != .SUCCESS {
		fmt.eprintf("vulkan: CreateSampler (atlas): %v\n", res)
		return false
	}

	return true
}

destroy_upload :: proc(r: ^Renderer, f: ^Font_Upload) {
	if f.texture.image != 0 do destroy_image(r, &f.texture)
	destroy_host_buffer(r.device, &f.pixels)
	f^ = {}
}

@(private)
destroy_images :: proc(r: ^Renderer) {
	s := &r.stream
	destroy_image(r, &s.font)
	destroy_image(r, &s.pictures)
	destroy_upload(r, &s.next)
	for &retired, i in s.retired {
		destroy_upload(r, &retired)
		destroy_host_buffer(r.device, &s.buffers[i])
	}
	destroy_host_buffer(r.device, &s.stage)
	s^ = {}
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
queue_font :: proc(
	r: ^Renderer,
	width: u32,
	pixels: []u8,
) -> bool {
	f: Font_Upload
	if !prepare_font(r, &f, width, pixels) do return false
	r.stream.width = width
	accept_font(r, &f)
	return true
}

picture_room :: proc(r: ^Renderer) -> int {
	if r.stream.count == len(r.stream.regions) do return 0
	return PICTURE_BUDGET - r.stream.bytes
}

// A pending frame can survive a redraw or surface resize. Don't let two
// copies target the same pixels in a single buffer-to-image operation.
picture_fits :: proc(r: ^Renderer, x, y, w, h: int) -> bool {
	if x < 0 ||
	   y < 0 ||
	   w <= 0 ||
	   h <= 0 ||
	   w > PICTURE_SIDE - x ||
	   h > PICTURE_SIDE - y ||
	   w * h * 4 > picture_room(r) {
		return false
	}
	for &copy in r.stream.regions[:r.stream.count] {
		left, top :=
			int(copy.imageOffset.x), int(copy.imageOffset.y)
		if x < left + int(copy.imageExtent.width) &&
		   y < top + int(copy.imageExtent.height) &&
		   left < x + w &&
		   top < y + h {
			return false
		}
	}
	return true
}

// A producer keeps ownership of the source bytes. Copy only accepted
// regions, leaving remaining work on the producer for the next frame.
queue_picture :: proc(
	r: ^Renderer,
	pixels: []u8,
	x, y, w, h: int,
) -> bool {
	s := &r.stream
	if !picture_fits(r, x, y, w, h) || len(pixels) != w * h * 4 do return false
	if s.pictures.image == 0 {
		if !create_image(r, &s.pictures, PICTURE_SIDE, PICTURE_SIDE, .R8G8B8A8_SRGB) do return false
		s.refresh = true
	}
	if s.stage.buffer == 0 {
		if !create_host_buffer(
			r,
			PICTURE_BUDGET,
			{.TRANSFER_SRC},
			&s.stage,
		) {
			destroy_host_buffer(r.device, &s.stage)
			return false
		}
	}
	mem.copy(
		mem.ptr_offset((^u8)(s.stage.mapped), s.bytes),
		raw_data(pixels),
		len(pixels),
	)
	s.regions[s.count] = {
		bufferOffset = vk.DeviceSize(s.bytes),
		imageSubresource = {
			aspectMask = {.COLOR},
			layerCount = 1,
		},
		imageOffset = {i32(x), i32(y), 0},
		imageExtent = {u32(w), u32(h), 1},
	}
	s.count += 1
	s.bytes += len(pixels)
	return true
}

@(private = "file")
copy_pixels :: proc(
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
	vk.CmdPipelineBarrier2(cmd, &dep)
	vk.CmdCopyBufferToImage(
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
	vk.CmdPipelineBarrier2(cmd, &dep)
}

@(private)
record_images :: proc(
	r: ^Renderer,
	cmd: vk.CommandBuffer,
	i: u32,
) {
	s := &r.stream
	retired := &s.retired[i]
	destroy_upload(r, retired)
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
			cmd,
			s.pictures.image,
			s.stage.buffer,
			s.regions[:s.count],
			!s.initialized,
		)
		s.stage, s.buffers[i] = s.buffers[i], s.stage
		s.initialized = true
		s.count, s.bytes = 0, 0
	}
	if s.refresh[i] {
		write_ui_descriptors(r, i)
		s.refresh[i] = false
	}
}
