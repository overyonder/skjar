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
	font, pictures, blocks, cache:  ^MTL.Texture,
	cache_ready:                    bool,
	cache_quad_bufs:                [MAX_FRAMES_IN_FLIGHT]^MTL.Buffer,
	glyph_sampler, picture_sampler: ^MTL.SamplerState,
	stage:                          ^MTL.Buffer,
	buffers:                        [MAX_FRAMES_IN_FLIGHT]^MTL.Buffer,
	regions:                        [64]Picture_Copy,
	count, bytes:                   int, // Pictures wait at the start of `regions`,
	block_count:                    int, // and blocks at its end.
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
	release(s.blocks)
	release(s.cache)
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
	if !stage_picture(r, &s.pictures, .RGBA8Unorm_sRGB, &s.regions[s.count], pixels, x, y, w, h) do return false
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
	if !stage_picture(r, &s.blocks, .BC7_RGBAUnorm_sRGB, &s.regions[len(s.regions) - 1 - s.block_count], blocks, x, y, w, h) do return false
	s.block_count += 1
	return true
}

// The first compressed picture needs a texture for all of them. A program that
// will show some can have it made while it starts, on whatever thread.
prepare_blocks :: proc(r: ^Renderer) -> bool {
	return open_sheet(r, &r.stream.blocks, .BC7_RGBAUnorm_sRGB)
}

@(private = "file")
open_sheet :: proc(
	r: ^Renderer,
	sheet: ^^MTL.Texture,
	format: MTL.PixelFormat,
) -> bool {
	if sheet^ != nil do return true
	NS.scoped_autoreleasepool()
	desc :=
		MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(
			format,
			PICTURE_SIDE,
			PICTURE_SIDE,
			false,
		)
	desc->setStorageMode(.Private)
	desc->setUsage({.ShaderRead})
	sheet^ = r.device->newTextureWithDescriptor(desc)
	return sheet^ != nil
}

@(private = "file")
stage_picture :: proc(
	r: ^Renderer,
	sheet: ^^MTL.Texture,
	format: MTL.PixelFormat,
	region: ^Picture_Copy,
	pixels: []u8,
	x, y, w, h: int,
) -> bool {
	s := &r.stream
	if !open_sheet(r, sheet, format) do return false
	if s.stage == nil {
		s.stage = r.device->newBufferWithLength(
			PICTURE_BUDGET,
			{.CPUCacheModeWriteCombined},
		)
		if s.stage == nil do return false
	}
	mem.copy(
		mem.ptr_offset((^u8)(s.stage->contents()), s.bytes),
		raw_data(pixels),
		len(pixels),
	)
	region^ = {
			offset = NS.UInteger(s.bytes),
			origin = {NS.UInteger(x), NS.UInteger(y), 0},
			size   = {NS.UInteger(w), NS.UInteger(h), 1},
		}
	// Blocks have to start at a multiple of their own size.
	s.bytes += (len(pixels) + 15) &~ 15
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
	if s.count + s.block_count == 0 do return true
	blit := cmd->blitCommandEncoder()
	if blit == nil do return false
	for &part, i in s.regions {
		if i >= s.count && i < len(s.regions) - s.block_count do continue
		// A row of blocks is four rows of pixels, and as many bytes as one.
		blit->copyFromBuffer(
			s.stage,
			part.offset,
			part.size.width * 4,
			0,
			part.size,
			i < s.count ? s.pictures : s.blocks,
			0,
			0,
			part.origin,
		)
	}
	blit->endEncoding()
	s.stage, s.buffers[slot] = s.buffers[slot], s.stage
	s.count, s.block_count, s.bytes = 0, 0, 0
	return true
}
