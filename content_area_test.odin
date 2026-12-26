#+test
package skjar

import "core:testing"
import "core:time"
import "gpu"
import "headless"

// Local layout and drawing at the final position must produce
// the same clips, hit tests and geometry, even across nested
// viewports, cache replays and a borrowed quad buffer.
@(test)
replay_content :: proc(t: ^testing.T) {
	ctx: Context
	init_context(&ctx, nil)
	defer destroy_context(&ctx)
	reader := headless.new_reader()
	defer headless.destroy_reader(reader)
	renderer: gpu.Renderer
	cache: Cache
	defer destroy_cache(&cache)
	input := headless.Input{
		mouse_x = 56, mouse_y = 96, mouse_inside = true,
		press_x = 56, press_y = 96, mouse_pressed = true,
	}
	original := input
	now := time.tick_now()
	buffer: [32]gpu.UI_Quad
	baseline: [dynamic]gpu.UI_Quad
	defer delete(baseline)
	clips: [dynamic]headless.Rect
	defer delete(clips)
	face: Font
	face.latin['A'] = {picture_rect(0, 0, 5, 9), 6}
	face.latin['?'] = {picture_rect(5, 0, 3, 9), 4}
	for pass in 0 ..< 4 {
		frame(&ctx, {300, 250}, &input, now)
		ctx.reader = reader
		headless.reader_frame(ctx.reader, "Content", 300, 250, 1)
		if pass == 2 do borrow_quads(&ctx, buffer[:])
		window_bar(&ctx, 40)
		page, panel: Content_Area
		x, y := f32(40), f32(80)
		if pass == 0 {
			headless.push_clip(&ctx, 0, 40, 300, 210)
			headless.push_clip(&ctx, 40, 80, 120, 210)
		} else {
			page = begin_content(&ctx, {0, 40, 300, 210})
			panel = begin_content(&ctx, {40, 40, 120, 210})
			x, y = 0, 0
		}
		headless.describe(&ctx, .Button, "Action")
		state := headless.pressable(&ctx, x, y, 40, 40)
		testing.expect(t, state.hovered && state.pressed)
		headless.read_line(&ctx, {x, y, 32, 24}, "Action")
		headless.read_focus(&ctx, {x, y, 40, 40})
		headless.publish_reader(ctx.reader)
		ctx.reader = nil
		scene := &reader.public
		if !testing.expect(t, len(scene.items) == 3 && scene.focus == 2) do return
		node := scene.items[2]
		testing.expect(t, headless.phrase(scene, node.title) == "Action")
		testing.expect(t, node.bounds == headless.Rect{40, 80, 40, 40})
		testing.expect(t, len(ctx.bar_controls) == 0)
		if begin_cache(&ctx, &cache, {x, y, 40, 40}) {
			push_rect(&ctx, x, y, 40, 40, 0xf08050)
			gradient(&ctx, {x, y, 10, 10}, 0xFF00, 0xFF)
		}
		end_cache(&ctx, &cache)
		rot := begin_rotation(&ctx, x+20, y+20, 90)
		stroke(&ctx, x+16, y+16, x+24, y+16, 0xFFAA00)
		end_rotation(&ctx, rot)
		tile := picture_rect(0, 0, 16, 16)
		push_image(&ctx, tile, x, y, 16, 16)
		fit_blocks(&ctx, tile, x, y, 24, 24, 1)
		push_glyph(&ctx, tile, x, y, 0, 2)
		push_line(&ctx, &face, x+8, y+15, "AAA", 0xFFFFFF)
		push_line(&ctx, &face, x+8, y+30, "AAA", 0xFFFFFF, max_w = 12)
		if pass == 0 {
			headless.pop_clip(&ctx)
			headless.pop_clip(&ctx)
		} else {
			end_content(&ctx, panel)
			end_content(&ctx, page)
		}
		testing.expect(t, input == original)
		testing.expect(t, ctx.origin == {} && ctx.bar == 40)
		quads, bounds := end_frame(&ctx, &renderer)
		if pass == 0 {
			append(&baseline, ..quads)
			append(&clips, ..bounds)
			continue
		}
		if !testing.expect(t, len(quads)==len(baseline)) do return
		for q, i in quads do testing.expect(t, q == baseline[i])
		if !testing.expect(t, len(bounds)==len(clips)) do return
		for c, i in bounds do testing.expect(t, c == clips[i])
	}
}
