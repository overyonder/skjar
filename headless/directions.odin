package headless

import "core:math"

// Save one focus per screen or dialog. A scroll offset is part
// of a control's content position, never its identity. Pane
// addresses are opaque keys, never dereferenced after layout.
Focus :: struct {
	id:         u64,
	rect:       Rect,
	pane:       [2]uintptr,
	origin:     [2]int,
	active:     [2]uintptr,
	reveal:     [2]int,
	adjustable: bool,
}

Directions :: struct {
	focus:        ^Focus,
	move:         Key,
	accept:       bool,
	scroll:       [2]f32,
	// Narrow a screen to the pane which owns its controls.
	region:       Rect,
	skip, prefer, reverse: bool,
	preferred:    int,
	// The focused editor supplies a borrowed value for an
	// on-screen keyboard. Valid only during this frame.
	field:        Field,
	// When scrolling has moved the selection offscreen, draw an
	// edge marker here instead of highlighting an unrelated item.
	marker:       Rect,
}

Field :: struct {
	active, pressed: bool,
	value:           string,
	caret:           int,
	kind:            Entry,
}

@(private)
Surface :: struct {
	key:                 uintptr,
	axis, offset, limit: int,
	rect:                Rect,
}

@(private)
Candidate :: struct {
	focus:   Focus,
	visible: Rect,
}

begin_directions :: proc(ctx: ^Frame, d: ^Directions) {
	assert(ctx.directions == nil && d.focus != nil)
	ctx.directions = d
	d.preferred, d.field, d.marker = -1, {}, {}
	// Some widgets use a temporary allocator while laying out their
	// contents. The frame retains both buffers across calls.
	if cap(ctx.candidates) == 0 do reserve(&ctx.candidates, 32)
	if cap(ctx.surfaces) == 0 do reserve(&ctx.surfaces, 4)
	clear(&ctx.candidates)
	clear(&ctx.surfaces)
}

direction_field :: proc(
	ctx: ^Frame,
	value: string,
	at: int,
	active, pressed: bool,
	kind: Entry = .Text,
) {
	d := ctx.directions
	if d == nil do d = ctx.traversal
	if d == nil || (!active && !pressed) || kind == .Read_Only do return
	if pressed || !d.field.pressed {
		d.field = {
			true,
			pressed,
			value,
			clamp(at, 0, len(value)),
			kind,
		}
	}
}

// Register only actionable rectangles. Hover, drag handles,
// scrims and tooltips remain ordinary pointer hit tests.
action_rect :: proc(
	ctx: ^Frame,
	x, y, w, h: f32,
	enabled := true,
) -> (
	hovered, pressed: bool,
) {
	state := pressable(ctx, x, y, w, h, enabled = enabled)
	return state.hovered, state.pressed
}

@(private)
intersect_rect :: proc(a, b: Rect) -> Rect {
	x, y := max(a.x, b.x), max(a.y, b.y)
	return {
		x,
		y,
		min(a.x + a.w, b.x + b.w) - x,
		min(a.y + a.h, b.y + b.h) - y,
	}
}

@(private)
same_control :: proc(a, b: Focus) -> bool {
	if a.rect.w == 0 do return false
	if a.id != 0 || b.id != 0 do return a.id == b.id
	return a.pane == b.pane && a.origin == b.origin
}

@(private)
add_control :: proc(ctx: ^Frame, rect: Rect, id: u64) -> bool {
	d := ctx.directions
	if d == nil do d = ctx.traversal
	if d.skip do return false
	clip := ctx.clips[current_clip_idx(ctx)]
	r := intersect_rect(rect, clip)
	if d.region.w > 0 do r = intersect_rect(r, d.region)
	visible := r.w >= 2 && r.h >= 2
	x, y := r.x + r.w / 2, r.y + r.h / 2
	if !visible {
		// A form may have buttons below the fold. A Tab can
		// reveal one through the scroll pane that clipped it.
		// Controls in other clips or on hidden pages stay out.
		if ctx.traversal == nil || rect.w < 2 || rect.h < 2 do return false
		matched := false
		#reverse for s in ctx.surfaces {
			if s.axis == 1 && r.w >= 2 && clip.y == s.rect.y && clip.h == s.rect.h {
				if rect.y+f32(s.offset) < clip.y || rect.y+f32(s.offset) >= clip.y+clip.h+f32(s.limit) do continue
				y = clamp(rect.y, clip.y, clip.y+clip.h-1)
			} else if s.axis == 0 && r.h >= 2 && clip.x == s.rect.x && clip.w == s.rect.w {
				if rect.x+f32(s.offset) < clip.x || rect.x+f32(s.offset) >= clip.x+clip.w+f32(s.limit) do continue
				x = clamp(rect.x, clip.x, clip.x+clip.w-1)
			} else do continue
			if contains(s.rect, x, y) {
				matched = true
				break
			}
		}
		if !matched do return false
		r = {}
	}
	next := Focus {
		rect   = rect,
		id     = id,
		origin = {
			int(math.round(rect.x)),
			int(math.round(rect.y)),
		},
	}
	// The innermost scroll pane owns each axis.
	#reverse for s in ctx.surfaces {
		if next.pane[s.axis] != 0 || !contains(s.rect, x, y) do continue
		next.pane[s.axis] = s.key
		next.origin[s.axis] += s.offset
	}
	if d.prefer {
		d.preferred, d.prefer = len(ctx.candidates), false
	}
	append(&ctx.candidates, Candidate{next, r})
	if !visible || !d.accept || !same_control(d.focus^, next) do return false
	d.accept = false
	return true
}

// Arrows along a focused track change its value. Orthogonal
// arrows and Tab still move between neighbouring controls.
direction_adjust :: proc(
	ctx: ^Frame,
	r: Rect,
	axis: Axis,
) -> int {
	d := ctx.directions
	if d == nil do d = ctx.traversal
	if d == nil || d.skip do return 0
	i := len(ctx.candidates)
	add_control(ctx, r, 0)
	if len(ctx.candidates) == i do return 0
	item := &ctx.candidates[i].focus
	item.adjustable = true
	if !same_control(d.focus^, item^) do return 0
	step := int(d.move == .Right) - int(d.move == .Left)
	if axis == .Vertical do step = int(d.move == .Up) - int(d.move == .Down)
	if step != 0 do d.move = .None
	return step
}

@(private)
direction_scroll :: proc(
	ctx: ^Frame,
	s: ^Scroll,
	target: ^int,
	r: Rect,
	limit: int,
	axis: Axis,
) {
	d := ctx.directions
	if d == nil do d = ctx.traversal
	if d == nil do return
	area := intersect_rect(r, ctx.clips[current_clip_idx(ctx)])
	if d.region.w > 0 do area = intersect_rect(area, d.region)
	if area.w <= 0 || area.h <= 0 do return
	i, key := int(axis), uintptr(s)
	f := d.focus
	selected := f.active[i]
	if selected == 0 && f.pane[i] == 0 do selected = key
	if selected == key && !s.dragging {
		delta := f.reveal[i]
		f.reveal[i] = 0
		if d.scroll[i] != 0 {
			v := f64(d.scroll[i]) + s.carry
			step := int(math.round(v))
			s.carry = v - f64(step)
			delta += step
			d.scroll[i] = 0
		}
		if delta != 0 {
			target^ = clamp(target^ + delta, 0, limit)
			s.current, s.target, s.since =
				f64(target^), target^, {}
		}
	}
	append(&ctx.surfaces, Surface{key, i, 0, limit, area})
}

// First prefer overlapping rows or columns. Use the gap
// between edges as well as centre distance for wide controls.
@(private)
neighbour :: proc(
	from, to: Rect,
	move: Key,
) -> (
	score: f32,
	ok: bool,
) {
	dx := to.x - from.x + (to.w - from.w) / 2
	dy := to.y - from.y + (to.h - from.h) / 2
	width, height := (from.w + to.w) / 2, (from.h + to.h) / 2
	if move == .Up || move == .Down {
		dx, dy = dy, dx
		width, height = height, width
	}
	if move == .Left || move == .Up do dx = -dx
	// A slightly offset row above a wide field must not steal
	// Left or Right from its neighbour on the same line.
	if dx <= 1 || abs(dy) >= height && (abs(dy) > dx || dx < width) do return
	gap := max(0, dx - width)
	cross := max(0, abs(dy) - height)
	aside := abs(dy)
	// A wide row is straight below everything above it, however far away its
	// centre is. The farther that is, the less more of it counts, so that no
	// window is too wide. In a line of controls, the nearest still comes first.
	if move == .Up || move == .Down do aside = max(aside * 160 / (aside + 400), aside - max(from.w, to.w) / 2)
	return gap + dx * 0.3 + aside * 0.4 + 3 * cross, true
}

// Return a clipped focus ring to paint above the finished view.
// A right-stick pan may take focus out of view. Only the next
// navigation gesture can select a different control.
end_directions :: proc(ctx: ^Frame) -> (ring: Rect) {
	d := ctx.directions
	if d == nil do d = ctx.traversal
	ctx.directions, ctx.traversal = nil, nil
	f := d.focus
	if ctx.reader != nil && ctx.reader.request.action == .Focus {
		if d.preferred < 0 do return {}
		f^ = {}
	}
	items := ctx.candidates[:]
	at := -1
	for item, i in items {
		if same_control(f^, item.focus) {
			at = i
			break
		}
	}
	old := f.rect
	area: [2]f32
	f.active, f.reveal = {}, {}
	hidden := false
	viewport := ctx.clips[current_clip_idx(ctx)]
	for s in ctx.surfaces {
		j := s.axis
		if s.rect.w * s.rect.h > area[j] {
			area[j], f.active[j] = s.rect.w * s.rect.h, s.key
		}
		if f.pane[j] != s.key do continue
		viewport = intersect_rect(viewport, s.rect)
		start := j == 0 ? s.rect.x : s.rect.y
		end := start + (j == 0 ? s.rect.w : s.rect.h)
		pos := f32(f.origin[j] - s.offset)
		size := j == 0 ? old.w : old.h
		if j == 0 do old.x = pos
		else do old.y = pos
		if pos + size <= start || pos >= end {
			hidden = true
			if d.accept {
				f.reveal[j] = int(
					pos - (start + end - size) / 2,
				)
				ctx.animating = true
			}
		}
	}
	if at < 0 &&
	   (!hidden || d.move != .None) &&
	   len(items) != 0 {
		at = max(0, d.preferred)
		if d.move == .Tab && d.reverse do at = len(items)-1
		if old.w > 0 {
			best := f32(1e30)
			for item, i in items {
				r := item.focus.rect
				score := abs(r.x - old.x) + abs(r.y - old.y)
				if score < best do best, at = score, i
			}
		}
	} else if at >= 0 && d.move == .Tab {
		at = (at + (d.reverse ? len(items)-1 : 1)) % len(items)
	} else if at >= 0 && d.move != .None {
		from := items[at].focus.rect
		best := f32(1e30)
		next := at
		for item, i in items {
			score, ok := neighbour(
				from,
				item.focus.rect,
				d.move,
			)
			if ok && score < best do best, next = score, i
		}
		// At a virtualised edge, expose more content before
		// leaving the pane. No hidden row is activated.
		axis := int(d.move == .Up || d.move == .Down)
		for s in ctx.surfaces {
			if s.axis != axis || f.pane[axis] != s.key do continue
			if next != at && items[next].focus.pane[axis] == s.key do continue
			extent := axis == 0 ? s.rect.w : s.rect.h
			step := int(clamp(extent / 4, 24, 96))
			if d.move == .Left || d.move == .Up do step = -step
			delta :=
				clamp(s.offset + step, 0, s.limit) - s.offset
			if delta == 0 do continue
			f.reveal[axis] = delta
			next = at
			ctx.animating = true
		}
		at = next
	}
	if at < 0 && hidden && viewport.w > 0 && viewport.h > 0 {
		w, h := min(old.w, viewport.w), min(old.h, viewport.h)
		if old.x + old.w <= viewport.x || old.x >= viewport.x + viewport.w do w = min(w, 5)
		if old.y + old.h <= viewport.y || old.y >= viewport.y + viewport.h do h = min(h, 5)
		d.marker = {
			clamp(
				old.x,
				viewport.x,
				viewport.x + viewport.w - w,
			),
			clamp(
				old.y,
				viewport.y,
				viewport.y + viewport.h - h,
			),
			w,
			h,
		}
	}
	if at >= 0 {
		item := items[at]
		ring = item.visible
		active, reveal := f.active, f.reveal
		f^ = item.focus
		f.active, f.reveal = active, reveal
	}
	for s in ctx.surfaces {
		i := s.axis
		if f.pane[i] != s.key do continue
		f.active[i] = s.key
		if at < 0 || d.move == .None || f.reveal[i] != 0 do continue
		r := f.rect
		pos, size, low, extent := r.x, r.w, s.rect.x, s.rect.w
		if i == 1 do pos, size, low, extent = r.y, r.h, s.rect.y, s.rect.h
		delta := int(
			pos -
			clamp(pos, low, max(low, low + extent - size)),
		)
		f.reveal[i] =
			clamp(s.offset + delta, 0, s.limit) - s.offset
		ctx.animating |= f.reveal[i] != 0
	}
	return
}

// Opt in on pages whose immediate controls do not have IDs.
// Share the gamepad's visible rectangles and scroll positions,
// while keeping its layout and shortcuts independent.
begin_traversal :: proc(ctx: ^Frame, d: ^Directions, focus: ^Focus) -> bool {
	input := ctx.input
	if ctx.tab_count != 0 || input.mouse_pressed || input.context_pressed ||
	   input.scroll_x != 0 || input.scroll_y != 0 {
		focus^ = {}
		return false
	}
	active := focus.rect.w > 0 || ctx.reader != nil && ctx.reader.request.action == .Focus
	for &key, i in input_keys(input) {
		event := stroke(input, i)
		modifiers := event.modifiers
		if .Ctrl in modifiers || .Alt in modifiers || .Command in modifiers {
			continue
		}
		#partial switch key {
		case .Tab:
			d.move, d.reverse = .Tab, .Shift in modifiers
			active = true
		case .Enter, .Space:
			if !active || event.repeat do continue
			d.accept = true
		case .Left, .Right:
			if !active || !focus.adjustable {
				focus^ = {}
				return false
			}
			d.move = key
		case .Escape, .Up, .Down, .Home, .End, .Page_Up, .Page_Down:
			focus^ = {}
			return false
		case: continue
		}
		input.consumed += {key}
		key = .None
	}
	if !active do return false
	d.focus = focus
	begin_directions(ctx, d)
	ctx.traversal, ctx.directions = d, nil
	return true
}
