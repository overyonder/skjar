package gpu

import "core:mem"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

Font_Upload :: struct {
	texture: ^MTL.Texture,
}

@(private)
Picture_Copy :: struct {
	offset: NS.UInteger,
	origin: MTL.Origin,
	size:   MTL.Size,
}

@(private)
Image_Stream :: struct {
	width:                          u32,
	font, pictures, cache, blocks:  ^MTL.Texture,
	cache_ready:                    bool,
	cache_quad_bufs:                [MAX_FRAMES_IN_FLIGHT]^MTL.Buffer,
	glyph_sampler, picture_sampler: ^MTL.SamplerState,
	stage:                          ^MTL.Buffer,
	buffers:                        [MAX_FRAMES_IN_FLIGHT]^MTL.Buffer,
	regions:                        [64]Picture_Copy,
	block_regions:                  [256]Picture_Copy,
	count, block_count, bytes:      int,
}

@(private)
make_sampler :: proc(
	r: ^Renderer,
	filter: MTL.SamplerMinMagFilter,
) -> ^MTL.SamplerState {
	desc := MTL.SamplerDescriptor.alloc()->init()
	defer desc->release()
	desc->setMinFilter(.Linear)
	desc->setMagFilter(filter)
	desc->setSAddressMode(.ClampToEdge)
	desc->setTAddressMode(.ClampToEdge)
	return r.device->newSamplerStateWithDescriptor(desc)
}

// The new atlas is immutable once handed to a command buffer. Metal
// retains the old one until the last frame that uses it has finished.
prepare_font :: proc(
	r: ^Renderer,
	f: ^Font_Upload,
	width: u32,
	pixels: []u8,
) -> bool {
	if width == 0 || len(pixels) == 0 || len(pixels) % int(width) != 0 do return false
	NS.scoped_autoreleasepool()
	w, h :=
		NS.UInteger(width),
		NS.UInteger(len(pixels) / int(width))
	desc :=
		MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(
			.R8Unorm,
			w,
			h,
			false,
		)
	// The descriptor defaults to CPU-writable texture storage on both
	// Apple (shared) and Intel (managed). replaceRegion uploads the pixels.
	desc->setUsage({.ShaderRead})
	f.texture = r.device->newTextureWithDescriptor(desc)
	if f.texture == nil do return false
	f.texture->replaceRegion(
		{size = {w, h, 1}},
		0,
		raw_data(pixels),
		w,
	)
	return true
}

destroy_upload :: proc(r: ^Renderer, f: ^Font_Upload) {
	release(f.texture)
	f^ = {}
}

accept_font :: proc(r: ^Renderer, f: ^Font_Upload) {
	release(r.stream.font)
	r.stream.font, f.texture = f.texture, nil
}

@(private)
destroy_images :: proc(r: ^Renderer) {
	s := &r.stream
	release(s.font)
	release(s.pictures)
	release(s.cache)
	release(s.blocks)
	release(s.glyph_sampler)
	release(s.picture_sampler)
	release(s.stage)
	for buffer in s.buffers do release(buffer)
	for buffer in s.cache_quad_bufs do release(buffer)
	s^ = {}
}

@(private)
ensure_cache_texture :: proc(r: ^Renderer) -> bool {
	s := &r.stream
	if s.cache != nil do return true
	NS.scoped_autoreleasepool()
	desc := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(
		.BGRA8Unorm_sRGB,
		CACHE_SIDE,
		CACHE_SIDE,
		false,
	)
	desc->setStorageMode(.Private)
	desc->setUsage({.ShaderRead, .RenderTarget})
	s.cache = r.device->newTextureWithDescriptor(desc)
	s.cache_ready = false
	return s.cache != nil
}

@(private)
picture_bounds :: #force_inline proc(
	region: ^Picture_Copy,
) -> (
	x, y, w, h: int,
) {
	return int(
		region.origin.x,
	), int(region.origin.y), int(region.size.width), int(region.size.height)
}

queue_picture :: proc(
	r: ^Renderer,
	pixels: []u8,
	x, y, w, h: int,
) -> bool {
	s := &r.stream
	if !picture_fits(r, x, y, w, h) || len(pixels) != w * h * 4 do return false
	if s.pictures == nil {
		NS.scoped_autoreleasepool()
		desc :=
			MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(
				.RGBA8Unorm_sRGB,
				PICTURE_SIDE,
				PICTURE_SIDE,
				false,
			)
		desc->setStorageMode(.Private)
		desc->setUsage({.ShaderRead})
		s.pictures = r.device->newTextureWithDescriptor(desc)
		if s.pictures == nil do return false
	}
	if !stage_picture(r, pixels) do return false
	s.regions[s.count] = {
			offset = NS.UInteger(s.bytes),
			origin = {NS.UInteger(x), NS.UInteger(y), 0},
			size   = {NS.UInteger(w), NS.UInteger(h), 1},
		}
	s.count += 1
	s.bytes += len(pixels)
	return true
}

@(private = "file")
stage_picture :: proc(r: ^Renderer, bytes: []u8) -> bool {
	s := &r.stream
	if s.stage == nil {
		s.stage = r.device->newBufferWithLength(PICTURE_BUDGET, {.CPUCacheModeWriteCombined})
		if s.stage == nil do return false
	}
	mem.copy(mem.ptr_offset((^u8)(s.stage->contents()), s.bytes), raw_data(bytes), len(bytes))
	return true
}

queue_blocks :: proc(r: ^Renderer, blocks: []u8, x, y, w, h: int) -> bool {
	s := &r.stream
	if !blocks_fit(r, x, y, w, h) || len(blocks) != block_bytes(w, h) do return false
	if s.blocks == nil {
		NS.scoped_autoreleasepool()
		desc := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(.BC7_RGBAUnorm_sRGB, BLOCK_SIDE, BLOCK_SIDE, false)
		desc->setStorageMode(.Private)
		desc->setUsage({.ShaderRead})
		s.blocks = r.device->newTextureWithDescriptor(desc)
		if s.blocks == nil do return false
	}
	s.bytes = (s.bytes+15) &~ int(15)
	if !stage_picture(r, blocks) do return false
	s.block_regions[s.block_count] = {
		offset = NS.UInteger(s.bytes),
		origin = {NS.UInteger(x), NS.UInteger(y), 0},
		size   = {NS.UInteger((w+3)&~int(3)), NS.UInteger((h+3)&~int(3)), 1},
	}
	s.block_count += 1
	s.bytes += len(blocks)
	return true
}

// The queue orders writes to the picture sheet after the previous read.
// Recycle staging memory only after the corresponding slot completes.
@(private)
record_images :: proc(
	s: ^Image_Stream,
	cmd: ^MTL.CommandBuffer,
	slot: u32,
) -> bool {
	if s.bytes == 0 do return true
	blit := cmd->blitCommandEncoder()
	if blit == nil do return false
	for &part in s.regions[:s.count] {
		blit->copyFromBuffer(
			s.stage,
			part.offset,
			part.size.width * 4,
			0,
			part.size,
			s.pictures,
			0,
			0,
			part.origin,
		)
	}
	// A row of blocks is four pixels high, at four bytes a pixel of its width.
	for &part in s.block_regions[:s.block_count] {
		blit->copyFromBuffer(s.stage, part.offset, part.size.width * 4, 0, part.size, s.blocks, 0, 0, part.origin)
	}
	blit->endEncoding()
	s.stage, s.buffers[slot] = s.buffers[slot], s.stage
	s.count, s.block_count, s.bytes = 0, 0, 0
	return true
}
