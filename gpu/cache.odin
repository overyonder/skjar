package gpu

MAX_CACHE_BAKES :: 32

Cache_Bake :: struct {
	x, y, w, h:   i32,
	origin:       [2]f32,
	logical_size: [2]f32,
	first, count: u32,
}

@(private)
Cache_Atlas :: struct {
	gen:         u32,
	shelf_x:     i32,
	shelf_y:     i32,
	shelf_h:     i32,
	needs_reset: bool,
	bakes:       [MAX_CACHE_BAKES]Cache_Bake,
	bake_count:  int,
	quads:       [dynamic]UI_Quad,
}

cache_generation :: #force_inline proc(r: ^Renderer) -> u32 {
	return r.cache_atlas.gen
}

// Allocate or reuse a pixel-aligned region in the GPU cache atlas and
// enqueue its quads for a one-time offscreen render before the main pass.
queue_cache_bake :: proc(
	r: ^Renderer,
	prev_gen: u32,
	prev_rect: [4]i32,
	prev_alloc: [2]i32,
	pw, ph: i32,
	origin, logical_size: [2]f32,
	quads: []UI_Quad,
) -> (
	rect: [4]i32,
	alloc: [2]i32,
	gen: u32,
	ok: bool,
) {
	a := &r.cache_atlas
	if pw <= 0 ||
	   ph <= 0 ||
	   pw > CACHE_SIDE ||
	   ph > CACHE_SIDE ||
	   len(quads) == 0 ||
	   a.bake_count >= MAX_CACHE_BAKES {
		return
	}
	if !ensure_cache_texture(r) do return
	if a.gen == 0 do a.gen = 1
	if a.needs_reset && a.bake_count == 0 {
		a.shelf_x, a.shelf_y, a.shelf_h = 0, 0, 0
		a.gen += 1
		a.needs_reset = false
	}

	if prev_gen == a.gen &&
	   prev_alloc.x > 0 &&
	   pw <= prev_alloc.x &&
	   ph <= prev_alloc.y {
		rect = {prev_rect.x, prev_rect.y, pw, ph}
		alloc = prev_alloc
	} else {
		pad :: i32(1)
		if a.shelf_x + pw > CACHE_SIDE {
			a.shelf_x = 0
			a.shelf_y += a.shelf_h + pad
			a.shelf_h = 0
		}
		if a.shelf_y + ph > CACHE_SIDE {
			if a.bake_count > 0 {
				// Defer reset until the next frame so already-queued bakes
				// cannot be overwritten in the same command buffer.
				a.needs_reset = true
				return
			}
			a.shelf_x, a.shelf_y, a.shelf_h = 0, 0, 0
			a.gen += 1
		}
		ax, ay := a.shelf_x, a.shelf_y
		a.shelf_x += pw + pad
		a.shelf_h = max(a.shelf_h, ph)
		rect = {ax, ay, pw, ph}
		alloc = {pw, ph}
	}

	first := u32(len(a.quads))
	append(&a.quads, ..quads)
	a.bakes[a.bake_count] = {
		x            = rect[0],
		y            = rect[1],
		w            = rect[2],
		h            = rect[3],
		origin       = origin,
		logical_size = logical_size,
		first        = first,
		count        = u32(len(quads)),
	}
	a.bake_count += 1
	return rect, alloc, a.gen, true
}

@(private)
finish_cache_bakes :: proc(r: ^Renderer) {
	a := &r.cache_atlas
	if a.bake_count == 0 && len(a.quads) == 0 do return
	a.bake_count = 0
	delete(a.quads)
	a.quads = nil
}

@(private)
abort_cache_bakes :: proc(r: ^Renderer) {
	a := &r.cache_atlas
	if a.bake_count == 0 do return
	a.bake_count = 0
	delete(a.quads)
	a.quads = nil
	a.shelf_x, a.shelf_y, a.shelf_h = 0, 0, 0
	a.gen += 1
	a.needs_reset = false
}

@(private)
destroy_cache_atlas :: proc(a: ^Cache_Atlas) {
	delete(a.quads)
	a^ = {}
}
