package skjar

import "headless"

Content_Area :: struct {
	parent:     headless.Rect,
	offset:     [2]f32,
	bar:        f32,
	first_clip: int,
}

// Draw and hit-test a page in its own units, below a window
// caption or inside a pane. Keep the quad buffer write-only.
begin_content :: proc(
	ctx: ^Context, r: headless.Rect,
) -> Content_Area {
	parent := headless.Rect{
		ctx.origin.x, ctx.origin.y, ctx.width, ctx.height,
	}
	area := Content_Area{
		parent, {r.x, r.y}, ctx.bar, len(ctx.clips),
	}
	headless.push_clip(ctx, r.x, r.y, r.w, r.h)
	ctx.clips[area.first_clip].x -= r.x
	ctx.clips[area.first_clip].y -= r.y
	ctx.origin += area.offset
	ctx.width, ctx.height = r.w, r.h
	ctx.bar = max(0, ctx.bar-r.y)
	translate_pointer(ctx.input, -area.offset)
	return area
}

end_content :: proc(ctx: ^Context, area: Content_Area) {
	translate_pointer(ctx.input, area.offset)
	headless.pop_clip(ctx)
	for &clip in ctx.clips[area.first_clip:] {
		clip.x += area.offset.x
		clip.y += area.offset.y
	}
	p := area.parent
	ctx.width, ctx.height = p.w, p.h
	ctx.origin, ctx.bar = {p.x, p.y}, area.bar
}

@(private = "file")
translate_pointer :: proc(i: ^headless.Input, d: [2]f32) {
	i.mouse_x += d.x
	i.mouse_y += d.y
	i.press_x += d.x
	i.press_y += d.y
	i.release_x += d.x
	i.release_y += d.y
	i.context_x += d.x
	i.context_y += d.y
}

@(private)
window_rect :: #force_inline proc "contextless" (
	ctx: ^Context, x, y, w, h: f32,
) -> [4]f32 {
	return {x+ctx.origin.x, y+ctx.origin.y, w, h}
}
