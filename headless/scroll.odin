package headless

import "core:math"
import "core:math/ease"
import "core:time"

// Keep a pixel target for keyboard navigation and a separate displayed
// position. Even a file list taller than 2^24 pixels needs pixel accuracy.
Scroll :: struct {
	from, current, carry: f64,
	target:               int,
	since:                time.Tick,
	ready, dragging:      bool,
	grab:                 f64, // fraction of the thumb under the pointer
}

@(private = "file")
scroll_position :: proc(
	ctx: ^Frame,
	s: ^Scroll,
	target: ^int,
	limit: int,
	height: f32,
	over: bool,
	wheel_delta: f32,
) -> int {
	inp := ctx.input
	target^ = clamp(target^, 0, limit)
	if !s.ready {
		s.ready = true
		s.target, s.current = target^, f64(target^)
	}
	// Click what was on screen when the button went down.
	if over &&
	   inp.mouse_pressed &&
	   s.since != {} &&
	   !s.dragging {
		target^ = clamp(int(math.round(s.current)), 0, limit)
		s.since = {}
	}
	if s.since != {} {
		t :=
			f64(time.tick_diff(s.since, ctx.now)) /
			f64(145 * time.Millisecond)
		if t >= 1 || ctx.reduced_motion {
			s.current = f64(s.target)
			s.since = {}
		} else {
			s.current =
				s.from +
				(f64(s.target) - s.from) * ease.cubic_out(t)
		}
	}
	s.current = clamp(s.current, 0, f64(limit))
	wheel := over && wheel_delta != 0 && !s.dragging
	if wheel {
		change := f64(wheel_delta) * 3 + s.carry
		if change * (f64(target^) - s.current) < 0 do target^ = int(math.round(s.current))
		delta := int(math.round(change))
		s.carry = change - f64(delta)
		target^ = clamp(target^ + delta, 0, limit)
		if target^ == 0 || target^ == limit do s.carry = 0
	}
	if s.target != target^ || s.dragging {
		s.target = target^
		distance := abs(f64(s.target) - s.current)
		keys :=
			len(input_keys(inp)) > 0 &&
			distance <= 2 * f64(height)
		if !ctx.reduced_motion &&
		   !s.dragging &&
		   !inp.mouse_pressed &&
		   distance >= 1 &&
		   (wheel && !inp.direct_scroll || !wheel && keys) {
			s.since, s.from = ctx.now, s.current
		} else {
			s.current, s.since = f64(s.target), {}
		}
	}
	ctx.animating |= s.since != {}
	return int(math.round(s.current))
}

// An explicit section jump shares wheel timing. Limit the visible travel
// to one viewport even when the destination is millions of pixels away.
scroll_to :: proc(
	ctx: ^Frame,
	s: ^Scroll,
	target: ^int,
	position, total, height: int,
) {
	next := clamp(position, 0, max(0, total - height))
	origin := clamp(
		s.current,
		f64(next - height),
		f64(next + height),
	)
	target^ = next
	animate :=
		s.ready &&
		!ctx.reduced_motion &&
		abs(origin - f64(next)) >= 1
	s^ = {
		ready   = true,
		target  = next,
		current = f64(next),
	}
	if animate {
		s.from, s.current, s.since = origin, origin, ctx.now
		ctx.animating = true
	}
}

SCROLL_W :: 17
@(private = "file")
SCROLL_MARGIN :: 9
@(private = "file")
SCROLL_MIN_THUMB :: 32

Scrollbar :: struct {
	track, thumb, position: f32,
	hover:                  bool,
}

// The thumb and hit tests share the displayed position. A drag
// or continuous touchpad gesture follows the pointer without interpolation.
scroll_area :: proc(
	ctx: ^Frame,
	s: ^Scroll,
	target: ^int,
	x, y, w, h: f32,
	total: int,
	gutter: f32 = SCROLL_W,
	margin: f32 = SCROLL_MARGIN,
	minimum: f32 = SCROLL_MIN_THUMB,
	axis: Axis = .Vertical,
) -> (
	current: int,
	bar: Scrollbar,
) {
	wheel := ctx.input.scroll_y
	if axis == .Horizontal && ctx.input.scroll_x != 0 do wheel = ctx.input.scroll_x
	return scroll_axis(
		ctx,
		s,
		target,
		{x, y, w, h},
		total,
		gutter,
		margin,
		minimum,
		axis,
		wheel,
	)
}

// Leave vertical motion for the rows. Trackpad deltas and Shift+wheel
// also work over the pinned cells, but the thumb spans only moving cells.
scroll_columns :: proc(
	ctx: ^Frame,
	s: ^Scroll,
	r: Rect,
	extra: int,
	initial := 0,
	pinned: f32 = 0,
) -> (current: int, bar: Scrollbar) {
	if extra <= 0 || r.w <= 0 || r.h <= 0 {
		s^ = {}
		return
	}
	input := ctx.input
	over, _ := hit_rect(ctx, r.x - pinned, r.y, r.w + pinned, r.h)
	wheel := input.scroll_x
	if over && wheel == 0 &&
	   (input.shift_down || input.mouse_y >= r.y + r.h - SCROLL_W) {
		wheel, input.scroll_y = input.scroll_y, 0
	}
	target := s.ready ? s.target : initial
	return scroll_axis(
		ctx,
		s,
		&target,
		r,
		int(r.w) + extra,
		SCROLL_W,
		SCROLL_MARGIN,
		SCROLL_MIN_THUMB,
		.Horizontal,
		wheel,
		over,
	)
}

// Targets stay in whole pixels. The returned offsets follow the
// displayed thumbs, including during a wheel animation.
Scroll_Pane :: struct {
	x, y:                 int,
	horizontal, vertical: Scroll,
}

// Resolve both gutters before placing children or hit-testing the content.
// A scrollbar can cause overflow on the other axis.
scroll_view :: proc(
	r: Rect,
	width, height: int,
	gutter: f32 = SCROLL_W,
) -> (view: Rect) {
	view = r
	view.w, view.h = max(0, r.w), max(0, r.h)
	if view.w == 0 || view.h == 0 do return
	g := clamp(gutter, 0, min(r.w, r.h) * 0.5)
	wide, tall := width > int(r.w), height > int(r.h)
	if tall || wide && height > int(r.h - g) do view.w -= g
	if wide || tall && width > int(r.w - g) do view.h -= g
	return
}

scroll_pane :: proc(
	ctx: ^Frame,
	pane: ^Scroll_Pane,
	r: Rect,
	width, height: int,
	gutter: f32 = SCROLL_W,
	margin: f32 = SCROLL_MARGIN,
	minimum: f32 = SCROLL_MIN_THUMB,
) -> (
	view: Rect,
	x, y: int,
	horizontal, vertical: Scrollbar,
) {
	view = scroll_view(r, width, height, gutter)
	if view.w == 0 || view.h == 0 {
		pane^ = {}
		return
	}
	g := clamp(gutter, 0, min(r.w, r.h) * 0.5)

	// Never feed an ordinary wheel tick to both axes. Native
	// diagonal gestures keep their independent deltas.
	input := ctx.input
	dx, dy := input.scroll_x, input.scroll_y
	if pane.horizontal.dragging || pane.vertical.dragging {
		dx, dy = 0, 0
	} else if dx == 0 &&
	   view.h < r.h &&
	   (input.shift_down ||
			   view.w == r.w ||
			   input.mouse_y >= r.y + view.h) {
		dx, dy = dy, 0
	}
	x, horizontal = scroll_axis(
		ctx,
		&pane.horizontal,
		&pane.x,
		{r.x, r.y, view.w, r.h},
		width,
		g,
		margin,
		minimum,
		.Horizontal,
		dx,
	)
	y, vertical = scroll_axis(
		ctx,
		&pane.vertical,
		&pane.y,
		{r.x, r.y, r.w, view.h},
		height,
		g,
		margin,
		minimum,
		.Vertical,
		dy,
	)
	return
}

@(private = "file")
scroll_axis :: proc(
	ctx: ^Frame,
	s: ^Scroll,
	target: ^int,
	r: Rect,
	total: int,
	gutter, margin, minimum: f32,
	axis: Axis,
	wheel: f32,
	over_pinned := false,
) -> (
	current: int,
	bar: Scrollbar,
) {
	vertical := axis == .Vertical
	x, y, w, h := r.x, r.y, r.w, r.h
	extent := vertical ? h : w
	if total <= int(extent) || w <= 0 || h <= 0 {
		target^ = 0
		s^ = {}
		return
	}
	limit := total - int(extent)
	over, _ := hit_rect(ctx, x, y, w, h)
	inp := ctx.input
	count := len(ctx.surfaces)
	direction_scroll(ctx, s, target, r, limit, axis)
	current = scroll_position(
		ctx,
		s,
		target,
		limit,
		extent,
		over || over_pinned,
		wheel,
	)
	defer if len(ctx.surfaces) != count do ctx.surfaces[count].offset = current
	if gutter <= 0 {
		s.dragging = false
		return
	}
	// Keep some travel even when the pane is shorter than a normal thumb.
	pad := clamp(margin, 0, extent * 0.125)
	track := f64(extent - 2 * pad)
	thumb := clamp(
		track * f64(extent) / f64(total),
		min(f64(minimum), track * 0.75),
		track - min(1, track * 0.25),
	)
	run := track - thumb
	start := f64((vertical ? y : x) + pad)
	position := run * f64(current) / f64(limit)
	bar_area, _ := partition(
		r,
		vertical ? Axis.Horizontal : Axis.Vertical,
		gutter,
		true,
	)
	hover, hit := hit_rect(
		ctx,
		bar_area.x,
		bar_area.y,
		bar_area.w,
		bar_area.h,
	)
	press := vertical ? inp.press_y : inp.press_x
	if hover && inp.touch_drag != nil do inp.touch_drag^ = true
	if inp.mouse_pressed do s.dragging = hit
	if hit {
		offset := f64(press) - start - position
		s.grab =
			offset >= 0 && offset <= thumb ? offset / thumb : 0.5
	}
	if s.dragging && run > 0 {
		pointer :=
			hit ? press : vertical ? inp.mouse_y : inp.mouse_x
		if inp.mouse_released do pointer = vertical ? inp.release_y : inp.release_x
		position = clamp(
			f64(pointer) - start - s.grab * thumb,
			0,
			run,
		)
		current = int(math.round(position / run * f64(limit)))
		position = run * f64(current) / f64(limit)
		target^, s.target, s.current, s.since, s.carry =
			current, current, f64(current), {}, 0
	}
	if inp.mouse_released || !inp.mouse_down do s.dragging = false
	bar = {
		track    = f32(track),
		thumb    = f32(thumb),
		position = f32(position),
		hover    = hover || s.dragging,
	}
	return
}

// A half-open range and the offset of the first row. Keep the
// absolute offset in integers even beyond 2^24 pixels.
visible_rows :: proc(
	scroll: int,
	height: f32,
	stride, count: int,
) -> (
	first, end: int,
	top: f32,
) {
	if height <= 0 || stride <= 0 || count <= 0 do return
	at := max(0, scroll)
	first = min(count, at / stride)
	offset := at % stride
	end = min(
		count,
		first +
		(offset + int(math.ceil(height)) + stride - 1) / stride,
	)
	top = -f32(offset)
	return
}

// List positions are integral pixels, including during a seek
// through millions of files. Convert only on-screen offsets to f32.
List :: struct {
	selected: int,
	scroll:   int,
	motion:   Scroll,
}

// Keep selection policy (folded sections, expansion) with the caller.
destination :: proc(
	key: Key,
	selected, n, page: int,
	columns := 1,
) -> (
	int,
	bool,
) {
	#partial switch key {
	case .Home:
		return 0, true
	case .End:
		return n - 1, true
	case .Up:
		return selected - columns, true
	case .Down:
		return selected + columns, true
	case .Page_Up:
		return selected - page * columns, true
	case .Page_Down:
		return selected + page * columns, true
	case .Left:
		return selected - 1, true
	case .Right:
		return selected + 1, true
	}
	return selected, false
}

move :: proc(
	list: ^List,
	key: Key,
	n, stride: int,
	height: f32,
	overlap := 0,
) -> bool {
	if n <= 0 || stride <= 0 || key == .Left || key == .Right do return false
	page := max(1, int(height) / stride - overlap)
	at, moved := destination(key, list.selected, n, page)
	if !moved do return false
	list.selected = clamp(at, 0, n - 1)
	y := list.selected * stride
	list.scroll = clamp(
		list.scroll,
		min(y, y + stride - int(height)),
		y,
	)
	return true
}

scroll_keys :: proc(
	input: ^Input,
	list: ^List,
	n, stride: int,
	height: f32,
) {
	for key in input_keys(input) do move(list, key, n, stride, height)
}

// Selection work is paid only on a change. The caller can
// instead store sparse selections and handle row presses.
select_range :: proc(
	input: ^Input,
	selected: []bool,
	index: int,
	anchor: ^int,
) {
	if index < 0 || index >= len(selected) do return
	ctrl :=
		input.ctrl_down ||
		input.mouse_pressed && input.press_ctrl
	if input.shift_down &&
	   anchor != nil &&
	   anchor^ >= 0 &&
	   anchor^ < len(selected) {
		lo, hi := min(index, anchor^), max(index, anchor^)
		if !ctrl do for &v in selected do v = false
		for &v in selected[lo:hi + 1] do v = true
	} else {
		if !ctrl do for &v in selected do v = false
		selected[index] = !selected[index]
		if anchor != nil do anchor^ = index
	}
}
