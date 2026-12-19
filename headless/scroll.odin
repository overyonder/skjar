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
	grab:                 f64,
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
		target^ = int(math.round(s.current))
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
	gutter: f32 = 17,
	margin: f32 = 9,
	minimum: f32 = 32,
	axis: Axis = .Vertical,
) -> (
	current: int,
	bar: Scrollbar,
) {
	vertical := axis == .Vertical
	extent := vertical ? h : w
	limit := max(0, total - int(extent))
	over, _ := hit_rect(ctx, x, y, w, h)
	inp := ctx.input
	wheel :=
		vertical || inp.scroll_x == 0 ? inp.scroll_y : inp.scroll_x
	current = scroll_position(
		ctx,
		s,
		target,
		limit,
		extent,
		over,
		wheel,
	)
	if limit == 0 || extent <= 2 * margin {
		s.dragging = false
		return
	}
	track := f64(extent - 2 * margin)
	thumb := clamp(
		track * f64(extent) / f64(total),
		min(f64(minimum), track),
		track,
	)
	run := track - thumb
	start := f64((vertical ? y : x) + margin)
	position := run * f64(current) / f64(limit)
	bar_area :=
		vertical ? Rect{x + w - gutter, y, gutter, h} : Rect{x, y + h - gutter, w, gutter}
	hover, hit := hit_rect(
		ctx,
		bar_area.x,
		bar_area.y,
		bar_area.w,
		bar_area.h,
	)
	press := vertical ? inp.press_y : inp.press_x
	if hit {
		s.dragging = true
		offset := f64(press) - start - position
		s.grab =
			offset >= 0 && offset <= thumb ? offset : thumb / 2
	}
	if s.dragging && run > 0 {
		pointer :=
			hit ? press : vertical ? inp.mouse_y : inp.mouse_x
		if inp.mouse_released do pointer = vertical ? inp.release_y : inp.release_x
		position = clamp(f64(pointer) - start - s.grab, 0, run)
		current = int(math.round(position / run * f64(limit)))
		target^, s.target, s.current, s.since, s.carry =
			current, current, f64(current), {}, 0
	}
	if !ctx.input.mouse_down do s.dragging = false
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
