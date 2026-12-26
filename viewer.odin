package skjar

import "core:math"
import "core:strconv"
import "core:time"
import "headless"

fade_in :: proc(
	ctx: ^Context,
	start: time.Tick,
	duration := 110 * time.Millisecond,
) -> u8 {
	if ctx.reduced_motion || duration <= 0 do return 255
	age := time.tick_diff(start, ctx.now)
	if age >= duration do return 255
	ctx.animating = true
	t := 1 - clamp(f32(age) / f32(duration), 0, 1)
	return u8(255 * (1 - t * t))
}

// Stored pan is relative to the centre. Scroll targets measure from the
// top left, while drawing follows the displayed thumbs during animation.
// A facing spread keeps the gap between pages at a fixed screen width.
@(private)
viewer_region :: proc(
	ctx: ^Context,
	r: headless.Rect,
	g: ^headless.Pan,
	width, height: f32,
	gap: f32 = 0,
	start_top := false,
) -> (view, region: headless.Rect) {
	if g.zoom <= 0 do g.zoom = 1
	before := g.zoom
	w, h := width * before + gap, height * before
	view = headless.scroll_view(r, int(w), int(h))
	// Preserve the point being read when a sidebar opens or the window
	// changes size. Keep fractions out of the integer thumb round trip.
	if g.limits.x > 0 do g.dx *= f32(max(0, int(w) - int(view.w))) * 0.5 / g.limits.x
	if g.limits.y > 0 do g.dy *= f32(max(0, int(h) - int(view.h))) * 0.5 / g.limits.y
	input := ctx.input
	wheel := input.scroll_y
	defer input.scroll_y = wheel
	// A mouse wheel over the image zooms about the pointer. Trackpads,
	// Shift+wheel and the scrollbar gutters scroll the page.
	over, _ := headless.hit_rect(ctx, view.x, view.y, view.w, view.h)
	zoom := over && !input.direct_scroll && !input.shift_down && input.scroll_x == 0
	headless.pan_gesture(ctx, g, view, zoom)
	if zoom do input.scroll_y = 0
	if before != g.zoom {
		w, h = width * g.zoom + gap, height * g.zoom
		next := headless.scroll_view(r, int(w), int(h))
		g.dx += (view.w - next.w) * 0.5
		g.dy += (view.h - next.h) * 0.5
		view = next
	}
	p := &g.pane
	cx := f32(max(0, int(w) - int(view.w))) * 0.5
	cy := f32(max(0, int(h) - int(view.h))) * 0.5
	if start_top && !p.vertical.ready && g.dy == 0 && g.zoom == 1 do g.dy = cy
	g.limits = {cx, cy}
	wanted_x, wanted_y := int(math.round(cx - g.dx)), int(math.round(cy - g.dy))
	p.x, p.y = wanted_x, wanted_y
	x, y: int
	view, x, y = scroll_pane(ctx, p, r, int(w), int(h))
	if p.x != wanted_x do g.dx = cx - f32(p.x)
	if p.y != wanted_y do g.dy = cy - f32(p.y)
	g.dx, g.dy = clamp(g.dx, -cx, cx), clamp(g.dy, -cy, cy)
	region = {
		view.x + max(0, (view.w - w) / 2) - f32(x),
		view.y + max(0, (view.h - h) / 2) - f32(y),
		w,
		h,
	}
	return
}

image_viewer :: proc(
	ctx: ^Context,
	r: headless.Rect,
	pan: ^headless.Pan,
	image: Glyph,
	turns := 0,
	opacity := u8(255),
) -> bool {
	if image.w <= 0 || image.h <= 0 || r.w <= 0 || r.h <= 0 do return false
	w, h := image.w, image.h
	if turns & 1 != 0 do w, h = h, w
	scale := min(r.w / w, r.h / h)
	view, a := viewer_region(ctx, r, pan, w * scale, h * scale)
	headless.push_clip(ctx, view.x, view.y, view.w, view.h)
	push_image(ctx, image, a.x, a.y, a.w, a.h, turns, opacity)
	headless.pop_clip(ctx)
	return true
}

zoom_stepper :: proc(
	ctx: ^Context,
	r: headless.Rect,
	zoom: ^f32,
	font: ^Font = nil,
) -> (
	changed, reset: bool,
) {
	buf: [16]u8 = ---
	digits := strconv.write_int(
		buf[:],
		i64(zoom^ * 100 + 0.5),
		10,
	)
	buf[len(digits)] = '%'
	delta, clicked, _ := stepper(
		ctx,
		r,
		string(buf[:len(digits) + 1]),
		font,
		zoom^ > 0.2,
		zoom^ < 12,
		zoom = true,
	)
	if delta != 0 do zoom^ = clamp(zoom^ * (delta > 0 ? 1.25 : 0.8), 0.2, 12)
	if clicked do zoom^ = 1
	return delta != 0 || clicked, clicked
}

image_tools :: proc(
	ctx: ^Context,
	r: headless.Rect,
	pan: ^headless.Pan,
	turns: ^int,
	font: ^Font = nil,
	flip_side := false,
) -> (
	reset, flip: bool,
) {
	area := headless.centered(r, 354, r.h)
	x, y, h := area.x, area.y, area.h
	w := min(156, area.w * 0.45)
	_, clicked := zoom_stepper(
		ctx,
		{x, y, w, h},
		&pan.zoom,
		font,
	)
	if clicked do pan^, turns^, reset = {
			zoom = 1,
		}, 0, true
	x += w + 5
	rest := area.w - w - 5
	a, b := min(64, rest * 0.34), min(74, rest * 0.39)
	if button(ctx, x, y, a, h, "Fit", font = font, quiet = true) do pan^ = {
		zoom = 1,
	}
	if button(ctx, x + a, y, b, h, "Rotate", font = font, quiet = true) do turns^ = (turns^ + 1) & 3
	if flip_side do flip = button(ctx, x + a + b, y, rest - a - b, h, "Flip", font = font, quiet = true)
	return
}

Page_Image :: struct {
	image:       Glyph,
	opacity:     u8,
	placeholder: string,
}

@(private)
page_aspect :: proc(g: Glyph, turns: int) -> f32 {
	if g.w <= 0 || g.h <= 0 do return 0.75
	return turns & 1 == 0 ? g.w / g.h : g.h / g.w
}

// A facing pair shares a single page height. Pass nil for pan to show a
// static preview while page dimensions are still unknown.
page_spread :: proc(
	ctx: ^Context,
	r: headless.Rect,
	pan: ^headless.Pan,
	pages: []Page_Image,
	turns := 0,
	fit_width := false,
	font: ^Font = nil,
) {
	assert(len(pages) == 1 || len(pages) == 2)
	gap := f32(len(pages) - 1) * 5
	if r.w <= gap || r.h <= 0 do return
	a := page_aspect(pages[0].image, turns)
	b :=
		len(pages) == 2 ? page_aspect(pages[1].image, turns) : 0
	height := (r.w - gap) / (a + b)
	if !fit_width || pan == nil {
		height = min(height, r.h)
	} else if height > r.h {
		// Fit to the usable width once the vertical track is present.
		height = max(r.h, (r.w - gap - SCROLL_W) / (a + b))
	}
	width := height * (a + b)
	view, region := r, headless.centered(r, width + gap, height)
	if pan != nil do view, region = viewer_region(ctx, r, pan, width, height, gap, fit_width)
	left := region.x
	headless.push_clip(ctx, view.x, view.y, view.w, view.h)
	defer headless.pop_clip(ctx)
	for page, i in pages {
		w := (i == 0 ? a : b) * region.h
		if page.image.w > 0 {
			push_rect(
				ctx,
				left,
				region.y,
				w,
				region.h,
				0xffffff,
			)
			push_image(
				ctx,
				page.image,
				left,
				region.y,
				w,
				region.h,
				turns,
				page.opacity,
			)
		} else {
			label(
				ctx,
				{left, view.y, w, view.h},
				page.placeholder,
				ctx.theme.palette[.Secondary],
				font,
				.Center,
			)
		}
		left += w + gap
	}
}

// Pass zero height to hide the arrows while keeping shortcuts.
// Only the chosen slide needs to be resident.
carousel :: proc(
	ctx: ^Context,
	r: headless.Rect,
	caption: string,
	font: ^Font = nil,
	horizontal := true,
	vertical := false,
) -> (
	step: int,
) {
	if horizontal do step += int(headless.pressed(ctx.input, .Right)) - int(headless.pressed(ctx.input, .Left))
	if vertical do step += int(headless.pressed(ctx.input, .Down)) - int(headless.pressed(ctx.input, .Up))
	if r.h > 0 {
		direction := pagination(ctx, r, 0, 1, caption, font)
		if direction >= 0 do step = direction * 2 - 1
	}
	return clamp(step, -1, 1)
}
