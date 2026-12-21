#+test
package gpu

import "core:testing"

@(test)
cache_atlas_allocation_and_reset :: proc(t: ^testing.T) {
	// Test shelf allocation, in-place reuse, deferred mid-frame reset,
	// generation bump on overflow, and abort_cache_bakes without needing a GPU.
	a: Cache_Atlas
	defer destroy_cache_atlas(&a)

	// Simulate allocator logic directly on a Renderer whose cache texture is
	// already marked present (avoiding Vulkan device init in headless unit test).
	r: Renderer
	when ODIN_OS == .Darwin {
		// On Darwin check-only; texture handle stays nil in unit tests.
	} else {
		r.stream.cache.image = 1
	}
	defer {
		destroy_cache_atlas(&r.cache_atlas)
		when ODIN_OS != .Darwin {
			r.stream.cache.image = 0
		}
	}

	when ODIN_OS != .Darwin {
		quads := [2]UI_Quad{{rect = {0, 0, 10, 10}}, {rect = {10, 0, 10, 10}}}

		// First allocation places at (0, 0), gen = 1.
		r1, a1, g1, ok1 := queue_cache_bake(&r, 0, {}, {}, 2000, 2000, {0, 0}, {2000, 2000}, quads[:])
		testing.expect(t, ok1 && g1 == 1 && r1 == {0, 0, 2000, 2000} && a1 == {2000, 2000})

		// Second allocation sits beside it on the same shelf with 1px gutter.
		r2, a2, g2, ok2 := queue_cache_bake(&r, 0, {}, {}, 2000, 2000, {0, 0}, {2000, 2000}, quads[:])
		testing.expect(t, ok2 && g2 == 1 && r2 == {2001, 0, 2000, 2000} && a2 == {2000, 2000})

		// Third 2000x2000 wraps to next shelf (y = 2001).
		r3, a3, g3, ok3 := queue_cache_bake(&r, 0, {}, {}, 2000, 2000, {0, 0}, {2000, 2000}, quads[:])
		testing.expect(t, ok3 && g3 == 1 && r3 == {0, 2001, 2000, 2000} && a3 == {2000, 2000})

		// Fourth 2000x2000 sits at (2001, 2001).
		_, _, g4, ok4 := queue_cache_bake(&r, 0, {}, {}, 2000, 2000, {0, 0}, {2000, 2000}, quads[:])
		testing.expect(t, ok4 && g4 == 1)

		// Fifth overflows mid-frame: must NOT overwrite earlier queued bakes; defers reset.
		_, _, _, ok5 := queue_cache_bake(&r, 0, {}, {}, 2000, 2000, {0, 0}, {2000, 2000}, quads[:])
		testing.expect(t, !ok5 && r.cache_atlas.needs_reset && r.cache_atlas.gen == 1)

		// Finishing the frame clears pending bakes while keeping needs_reset armed.
		finish_cache_bakes(&r)
		testing.expect(t, r.cache_atlas.bake_count == 0 && len(r.cache_atlas.quads) == 0)

		// Next frame's first bake executes the deferred reset (gen -> 2) and lands at (0, 0).
		r6, a6, g6, ok6 := queue_cache_bake(&r, g1, r1, a1, 1200, 800, {0, 0}, {1200, 800}, quads[:])
		testing.expect(t, ok6 && g6 == 2 && r6 == {0, 0, 1200, 800} && a6 == {1200, 800})
		finish_cache_bakes(&r)

		// Re-baking the same cache at a smaller size reuses its slot in-place without advancing shelf_x.
		shelf_before := r.cache_atlas.shelf_x
		r7, a7, g7, ok7 := queue_cache_bake(&r, g6, r6, a6, 1000, 600, {0, 0}, {1000, 600}, quads[:])
		testing.expect(t, ok7 && g7 == 2 && r7 == {0, 0, 1000, 600} && a7 == {1200, 800})
		testing.expect(t, r.cache_atlas.shelf_x == shelf_before)

		// Aborting pending bakes bumps gen and resets shelf cleanly.
		abort_cache_bakes(&r)
		testing.expect(t, r.cache_atlas.bake_count == 0 && r.cache_atlas.gen == 3 && r.cache_atlas.shelf_x == 0)
	}
}
