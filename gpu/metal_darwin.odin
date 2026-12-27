package gpu

import "../headless"
import "../platform"
import "core:slice"
import NS "core:sys/darwin/Foundation"
import "core:time"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"

@(private)
Metal_Slot :: struct {
	quads, clips: ^MTL.Buffer,
	mapped:       []UI_Quad,
	rects:        []headless.Rect,
	command:      ^MTL.CommandBuffer,
	signal:       u64,
}

Renderer :: struct {
	win:                  ^platform.Window,
	layer:                ^CA.MetalLayer,
	device:               ^MTL.Device,
	queue:                ^MTL.CommandQueue,
	pipeline:             ^MTL.RenderPipelineState,
	clear_pipeline:       ^MTL.RenderPipelineState,
	completion:           ^MTL.SharedEvent,
	slots:                [MAX_FRAMES_IN_FLIGHT]Metal_Slot,
	quad_cap, clip_cap:   int,
	stream:               Image_Stream,
	has_blocks:           bool, // Reads BC7. Without it, don't queue any.
	cache_atlas:          Cache_Atlas,
	clear_color:          [4]f32,
	sequence:             u64,
	frame_index:          u32,
	ring_ready, reserved: bool,
	validation_errs:      u32,
	device_name:          [256]u8,
	device_name_len:      int,
}

@(private)
release :: #force_inline proc(p: rawptr) {
	if p != nil do (^NS.Object)(p)->release()
}

@(private)
metal_error :: proc(label: string, error: ^NS.Error) -> bool {
	if error != nil {
		platform.say("Metal", label, error->localizedDescription()->odinString())
	} else {
		platform.say("Metal", label, "failed")
	}
	return false
}

@(private)
make_pipeline :: proc(r: ^Renderer) -> bool {
	source ::
		#load("shaders/ui.vert.metal", string) +
		"\n" +
		#load("shaders/ui.frag.metal", string)
	str := NS.String.alloc()->initWithOdinString(source)
	defer str->release()
	lib, err := r.device->newLibraryWithSource(str, nil)
	if lib == nil do return metal_error("shader compilation", err)
	defer release(lib)
	vertex := lib->newFunctionWithName(NS.AT("ui_vert"))
	fragment := lib->newFunctionWithName(NS.AT("ui_frag"))
	defer release(vertex)
	defer release(fragment)
	if vertex == nil || fragment == nil do return metal_error("entry point", nil)
	desc := MTL.RenderPipelineDescriptor.alloc()->init()
	defer desc->release()
	desc->setVertexFunction(vertex)
	desc->setFragmentFunction(fragment)
	color := desc->colorAttachments()->objectAtIndexedSubscript(
		0,
	)
	color->setPixelFormat(.BGRA8Unorm_sRGB)
	color->setBlendingEnabled(true)
	color->setSourceRGBBlendFactor(.SourceAlpha)
	color->setDestinationRGBBlendFactor(.OneMinusSourceAlpha)
	color->setSourceAlphaBlendFactor(.One)
	color->setDestinationAlphaBlendFactor(.OneMinusSourceAlpha)
	r.pipeline, err = r.device->newRenderPipelineStateWithDescriptor(
		desc,
	)
	if r.pipeline == nil do return metal_error("pipeline", err)
	color->setBlendingEnabled(false)
	r.clear_pipeline, err = r.device->newRenderPipelineStateWithDescriptor(
		desc,
	)
	if r.clear_pipeline == nil do return metal_error("clear pipeline", err)
	return true
}

init_renderer :: proc(
	r: ^Renderer,
	win: ^platform.Window,
	atlas_w: u32,
	atlas_pixels: []u8,
) -> (
	ok: bool,
) {
	NS.scoped_autoreleasepool()
	defer if !ok do destroy_renderer(r)
	r.win = win
	r.device = MTL.CreateSystemDefaultDevice()
	if r.device == nil do return metal_error("device", nil)
	r.has_blocks = bool(r.device->supportsBCTextureCompression())
	r.device_name_len = copy(
		r.device_name[:],
		r.device->name()->odinString(),
	)
	r.queue = r.device->newCommandQueue()
	r.completion = r.device->newSharedEvent()
	if r.queue == nil || r.completion == nil || !make_pipeline(r) do return false
	r.quad_cap = MAX_UI_QUADS
	r.clip_cap = MAX_CLIP_RECTS
	for &slot in r.slots {
		slot.quads = r.device->newBufferWithLength(
			NS.UInteger(r.quad_cap * size_of(UI_Quad)),
			{.CPUCacheModeWriteCombined},
		)
		slot.clips = r.device->newBufferWithLength(
			NS.UInteger(r.clip_cap * size_of(headless.Rect)),
			{.CPUCacheModeWriteCombined},
		)
		if slot.quads == nil || slot.clips == nil do return false
		slot.mapped = slice.from_ptr(
			(^UI_Quad)(slot.quads->contents()),
			r.quad_cap,
		)
		slot.rects = slice.from_ptr(
			(^headless.Rect)(slot.clips->contents()),
			r.clip_cap,
		)
	}
	r.stream.glyph_sampler = make_sampler(r, .Nearest)
	r.stream.picture_sampler = make_sampler(r, .Linear)
	if r.stream.glyph_sampler == nil || r.stream.picture_sampler == nil do return false
	if !queue_font(r, atlas_w, atlas_pixels) do return false
	r.layer = CA.MetalLayer.alloc()->init()
	if r.layer == nil do return false
	r.layer->setDevice(r.device)
	r.layer->setPixelFormat(.BGRA8Unorm_sRGB)
	r.layer->setMaximumDrawableCount(MAX_FRAMES_IN_FLIGHT + 1)
	win.native.view->setLayer((^CA.Layer)(r.layer))
	win.native.view->setWantsLayer(true)
	return resize_renderer(r, nil)
}

destroy_renderer :: proc(r: ^Renderer) {
	NS.scoped_autoreleasepool()
	for &slot in r.slots {
		if slot.command != nil {
			slot.command->waitUntilCompleted()
			release(slot.command)
		}
		release(slot.quads)
		release(slot.clips)
	}
	destroy_images(r)
	destroy_cache_atlas(&r.cache_atlas)
	if r.layer != nil {
		r.win.native.view->setLayer(nil)
		r.win.native.view->setWantsLayer(false)
		release(r.layer)
	}
	release(r.clear_pipeline)
	release(r.pipeline)
	release(r.completion)
	release(r.queue)
	release(r.device)
	r^ = {}
}

renderer_device_name :: proc(r: ^Renderer) -> string {
	return string(r.device_name[:r.device_name_len])
}

presentation_name :: proc(r: ^Renderer) -> string {
	return "AppKit CAMetalLayer"
}

resize_renderer :: proc(r: ^Renderer, pixels: []u8) -> bool {
	NS.scoped_autoreleasepool()
	if len(pixels) > 0 && !queue_font(r, r.stream.width, pixels) do return false
	w, h := platform.buffer_size(r.win)
	r.ring_ready = w > 0 && h > 0
	if r.ring_ready {
		r.layer->setContentsScale(
			f64(platform.pixel_scale(r.win)),
		)
		r.layer->setDrawableSize({f64(w), f64(h)})
	}
	return true
}

// One increasing timeline for both slots. A zero timeout never blocks.
wait_frame :: proc(
	r: ^Renderer,
	slot: u32,
	timeout: time.Duration,
) -> bool {
	frame := &r.slots[slot]
	if frame.command == nil do return true
	if r.completion->signaledValue() < frame.signal {
		if frame.command->status() != .Error {
			if timeout <= 0 do return false
			ms := u64(1 + (timeout - 1) / time.Millisecond)
			if !r.completion->waitUntilSignaledValue(frame.signal, ms) && frame.command->status() != .Error do return false
		}
	}
	if frame.command->status() == .Error {
		NS.scoped_autoreleasepool()
		r.validation_errs += 1
		return metal_error(
			"command buffer",
			frame.command->error(),
		)
	}
	release(frame.command)
	frame.command = nil
	return true
}

try_frame :: proc(r: ^Renderer) -> (available, ok: bool) {
	if r.reserved do return true, true
	if r.win.native.minimized || !r.ring_ready do return false, true
	r.reserved = wait_frame(r, r.frame_index, 0)
	return r.reserved, r.validation_errs == 0
}

map_quads :: proc(r: ^Renderer) -> []UI_Quad {
	if !r.ring_ready || !r.reserved && !wait_frame(r, r.frame_index, 0) do return nil
	return r.slots[r.frame_index].mapped
}

@(private = "file")
record_cache_bakes_metal :: proc(
	r: ^Renderer,
	cmd: ^MTL.CommandBuffer,
	slot_idx: u32,
) -> bool {
	a := &r.cache_atlas
	if a.bake_count == 0 do return true
	stream := &r.stream
	slot := &r.slots[slot_idx]
	// Prefix one transparent clear quad per bake so sub-rects clear without
	// disturbing other live tiles in the cache atlas.
	total := len(a.quads) + a.bake_count
	bytes := NS.UInteger(total * size_of(UI_Quad))
	buf := stream.cache_quad_bufs[slot_idx]
	if buf == nil || buf->length() < bytes {
		release(buf)
		buf = r.device->newBufferWithLength(bytes, {.CPUCacheModeWriteCombined})
		if buf == nil do return false
		stream.cache_quad_bufs[slot_idx] = buf
	}
	dst := slice.from_ptr((^UI_Quad)(buf->contents()), total)
	copy(dst, a.quads[:])
	for &b, bi in a.bakes[:a.bake_count] {
		dst[len(a.quads) + bi] = UI_Quad {
			rect = {b.origin.x, b.origin.y, b.logical_size.x, b.logical_size.y},
		}
	}
	pass := MTL.RenderPassDescriptor.renderPassDescriptor()
	color := pass->colorAttachments()->objectAtIndexedSubscript(0)
	color->setTexture(stream.cache)
	color->setLoadAction(stream.cache_ready ? .Load : .Clear)
	color->setStoreAction(.Store)
	color->setClearColor({0, 0, 0, 0})
	stream.cache_ready = true
	encoder := cmd->renderCommandEncoderWithDescriptor(pass)
	if encoder == nil do return false
	encoder->setVertexBuffer(buf, 0, 0)
	encoder->setFragmentBuffer(slot.clips, 0, 1)
	encoder->setFragmentTexture(stream.font, 2)
	encoder->setFragmentTexture(stream.pictures != nil ? stream.pictures : stream.font, 3)
	encoder->setFragmentTexture(stream.font, 4)
	encoder->setFragmentTexture(stream.blocks != nil ? stream.blocks : stream.font, 5)
	encoder->setFragmentSamplerState(stream.glyph_sampler, 2)
	encoder->setFragmentSamplerState(stream.picture_sampler, 3)
	encoder->setFragmentSamplerState(stream.glyph_sampler, 4)
	encoder->setFragmentSamplerState(stream.picture_sampler, 5)
	texel_w := 1 / f32(stream.font->width())
	texel_h := 1 / f32(stream.font->height())
	for &b, bi in a.bakes[:a.bake_count] {
		encoder->setViewport({
			originX = f64(b.x),
			originY = f64(b.y),
			width   = f64(b.w),
			height  = f64(b.h),
			znear   = 0,
			zfar    = 1,
		})
		encoder->setScissorRect({
			x      = NS.UInteger(b.x),
			y      = NS.UInteger(b.y),
			width  = NS.UInteger(b.w),
			height = NS.UInteger(b.h),
		})
		pc := Push_Constants {
			screen_w = b.logical_size.x,
			screen_h = b.logical_size.y,
			texel_w  = texel_w,
			texel_h  = texel_h,
			origin_x = b.origin.x,
			origin_y = b.origin.y,
		}
		encoder->setVertexBytes(&pc, size_of(pc), 1)
		encoder->setRenderPipelineState(r.clear_pipeline)
		encoder->drawPrimitives(
			.TriangleStrip,
			0,
			4,
			1,
			NS.UInteger(len(a.quads) + bi),
		)
		encoder->setRenderPipelineState(r.pipeline)
		encoder->drawPrimitives(
			.TriangleStrip,
			0,
			4,
			NS.UInteger(b.count),
			NS.UInteger(b.first),
		)
	}
	encoder->endEncoding()
	return true
}

@(private)
encode_frame :: proc(
	r: ^Renderer,
	cmd: ^MTL.CommandBuffer,
	target: ^MTL.Texture,
	count: int,
) -> bool {
	slot := &r.slots[r.frame_index]
	stream := &r.stream
	if !record_images(stream, cmd, r.frame_index) do return false
	if !record_cache_bakes_metal(r, cmd, r.frame_index) do return false
	pass := MTL.RenderPassDescriptor.renderPassDescriptor()
	color := pass->colorAttachments()->objectAtIndexedSubscript(
		0,
	)
	color->setTexture(target)
	color->setLoadAction(.Clear)
	color->setStoreAction(.Store)
	c := r.clear_color
	color->setClearColor(
		{f64(c.r), f64(c.g), f64(c.b), f64(c.a)},
	)
	encoder := cmd->renderCommandEncoderWithDescriptor(pass)
	if encoder == nil do return false
	encoder->setRenderPipelineState(r.pipeline)
	pc := Push_Constants {
		screen_w = f32(r.win.width),
		screen_h = f32(r.win.height),
		texel_w  = 1 / f32(stream.font->width()),
		texel_h  = 1 / f32(stream.font->height()),
	}
	encoder->setVertexBuffer(slot.quads, 0, 0)
	encoder->setVertexBytes(&pc, size_of(pc), 1)
	encoder->setFragmentBuffer(slot.clips, 0, 1)
	encoder->setFragmentTexture(stream.font, 2)
	encoder->setFragmentTexture(
		stream.pictures != nil ? stream.pictures : stream.font,
		3,
	)
	encoder->setFragmentTexture(
		stream.cache != nil ? stream.cache : stream.font,
		4,
	)
	encoder->setFragmentTexture(stream.blocks != nil ? stream.blocks : stream.font, 5)
	encoder->setFragmentSamplerState(stream.glyph_sampler, 2)
	encoder->setFragmentSamplerState(stream.picture_sampler, 3)
	encoder->setFragmentSamplerState(stream.glyph_sampler, 4)
	encoder->setFragmentSamplerState(stream.picture_sampler, 5)
	if count > 0 do encoder->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(count))
	encoder->endEncoding()
	return true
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
) -> bool {
	for j in 0 ..< MAX_FRAMES_IN_FLIGHT {
		if !wait_frame(r, u32(j), 2 * time.Second) do return false
	}
	if want_quads > r.quad_cap {
		new_cap := next_capacity(r.quad_cap, want_quads)
		bytes := NS.UInteger(new_cap * size_of(UI_Quad))
		fresh: [MAX_FRAMES_IN_FLIGHT]^MTL.Buffer
		for j in 0 ..< MAX_FRAMES_IN_FLIGHT {
			fresh[j] = r.device->newBufferWithLength(
				bytes,
				{.CPUCacheModeWriteCombined},
			)
			if fresh[j] == nil {
				for k in 0 ..< j do release(fresh[k])
				return false
			}
		}
		for j in 0 ..< MAX_FRAMES_IN_FLIGHT {
			release(r.slots[j].quads)
			r.slots[j].quads = fresh[j]
			r.slots[j].mapped = slice.from_ptr(
				(^UI_Quad)(fresh[j]->contents()),
				new_cap,
			)
		}
		r.quad_cap = new_cap
	}
	if want_clips > r.clip_cap {
		new_cap := next_capacity(r.clip_cap, want_clips)
		bytes := NS.UInteger(new_cap * size_of(headless.Rect))
		fresh: [MAX_FRAMES_IN_FLIGHT]^MTL.Buffer
		for j in 0 ..< MAX_FRAMES_IN_FLIGHT {
			fresh[j] = r.device->newBufferWithLength(
				bytes,
				{.CPUCacheModeWriteCombined},
			)
			if fresh[j] == nil {
				for k in 0 ..< j do release(fresh[k])
				return false
			}
		}
		for j in 0 ..< MAX_FRAMES_IN_FLIGHT {
			release(r.slots[j].clips)
			r.slots[j].clips = fresh[j]
			r.slots[j].rects = slice.from_ptr(
				(^headless.Rect)(fresh[j]->contents()),
				new_cap,
			)
		}
		r.clip_cap = new_cap
	}
	return true
}

draw_frame :: proc(
	r: ^Renderer,
	quads: []UI_Quad,
	clips: []headless.Rect,
) -> Frame_Status {
	if r.win.native.minimized || !r.ring_ready {
		abort_cache_bakes(r)
		return .Minimized
	}
	if r.stream.font == nil {
		abort_cache_bakes(r)
		return .Error
	}
	if len(quads) > r.quad_cap || len(clips) > r.clip_cap {
		if !grow_ui_buffers(r, len(quads), len(clips)) {
			abort_cache_bakes(r)
			return .Error
		}
	}
	i := r.frame_index
	slot := &r.slots[i]
	if !wait_frame(r, i, 2 * time.Second) {
		abort_cache_bakes(r)
		return .Error
	}
	NS.scoped_autoreleasepool()
	if r.cache_atlas.bake_count == 0 && r.stream.cache_quad_bufs[i] != nil {
		release(r.stream.cache_quad_bufs[i])
		r.stream.cache_quad_bufs[i] = nil
	}
	if raw_data(quads) != raw_data(slot.mapped) do copy(slot.mapped, quads)
	copy(slot.rects, clips)
	drawable := r.layer->nextDrawable()
	if drawable == nil {
		abort_cache_bakes(r)
		return .Recreated
	}
	cmd := r.queue->commandBuffer()
	if cmd == nil || !encode_frame(r, cmd, drawable->texture(), len(quads)) {
		abort_cache_bakes(r)
		return .Error
	}
	r.sequence += 1
	slot.signal = r.sequence
	slot.command = cmd
	(^NS.Object)(cmd)->retain()
	cmd->encodeSignalEvent(
		(^MTL.Event)(r.completion),
		slot.signal,
	)
	cmd->presentDrawable((^MTL.Drawable)(drawable))
	cmd->commit()
	finish_cache_bakes(r)
	r.frame_index = (i + 1) % MAX_FRAMES_IN_FLIGHT
	r.reserved = false
	return .Presented
}
