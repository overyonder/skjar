package headless

import "core:math"

// A section covers [first,end) in the caller's flat item array.
// Parents precede children. No retained controls or row copies.
Section :: struct {
	first, end:                int,
	parent:                    int, // One-based index of the enclosing section
	after:                     int, // Exclusive subtree end, zero on a leaf
	top:                       int, // Cached logical pixel offset
	depth:                     int,
	folded, hidden, redundant: bool,
	indent:                    u8,
	number:                    u32, // One-based visible heading number, unchanged across hidden descendants
}

Section_Layout :: struct {
	cols, stride, heading, total: int,
	shown:                        int,
}

// Rebuild only when data, folds or cell dimensions change.
// Reset the layout to {} after modifying the section array.
index_sections :: proc(
	g: ^Section_Layout,
	sections: []Section,
	cols, stride, heading: int,
) {
	assert(cols > 0 && stride > 0 && heading >= 0)
	if g.cols == cols && g.stride == stride && g.heading == heading do return
	g^ = {
		cols    = cols,
		stride  = stride,
		heading = heading,
	}
	until := 0
	for &s, i in sections {
		s.indent = 0
		if s.parent != 0 {
			parent := &sections[s.parent - 1]
			s.indent = parent.indent + u8(!parent.redundant)
		}
		s.hidden = i < until || s.redundant
		s.top = g.total
		if !s.hidden do g.shown += 1
		s.number = u32(g.shown)
		if s.hidden do continue
		if s.folded do until = s.after
		g.total += section_height(s, cols, stride, heading)
	}
}

section_at :: proc(
	rows: []Section,
	value: int,
	by_pixel: bool,
) -> int {
	first, end := 0, len(rows)
	for first < end {
		i := first + (end - first) / 2
		v := by_pixel ? rows[i].top : rows[i].first
		if v <= value do first = i + 1
		else do end = i
	}
	return max(0, first - 1)
}

section_height :: proc(
	section: Section,
	cols, stride, heading: int,
) -> int {
	if section.hidden do return 0
	if section.folded || section.after != 0 do return heading
	return(
		heading +
		((section.end - section.first + cols - 1) / cols) *
			stride \
	)
}

// Hidden descendants keep the preceding number. A lower bound finds
// the real heading directly, even with a large folded subtree above it.
heading_index :: proc(rows: []Section, number: int) -> int {
	first, end := 0, len(rows)
	for first < end {
		mid := first + (end - first) / 2
		if int(rows[mid].number) < number do first = mid + 1
		else do end = mid
	}
	return first
}

heading_offset :: proc(s: Section, heading, limit: int) -> int {
	return max(
		0,
		s.top - min(int(s.indent), limit - 1) * heading,
	)
}

current_heading :: proc(
	rows: []Section,
	scroll, heading, limit: int,
) -> int {
	// The sticky parents occupy the top of the list. Follow the
	// deepest heading that has actually reached the stack.
	if len(rows) == 0 do return 0
	top := section_at(rows, scroll, true)
	at := section_at(rows, scroll + (limit - 1) * heading, true)
	for at > top &&
	    (rows[at].hidden ||
			    heading_offset(rows[at], heading, limit) >
				    scroll) {
		at = heading_index(
			rows,
			int(rows[at].number) - int(!rows[at].hidden),
		)
	}
	return int(rows[at].number)
}

// Skip collapsed subtrees when stepping through a selection.
visible_item :: proc(
	rows: []Section,
	position: int,
	backwards: bool,
) -> int {
	if len(rows) == 0 do return -1
	i := section_at(rows, position, false)
	for i >= 0 && i < len(rows) {
		s := &rows[i]
		if !s.hidden &&
		   !s.folded &&
		   s.after == 0 &&
		   s.end > s.first {
			if backwards && position >= s.first do return min(position, s.end - 1)
			if !backwards && position < s.end do return max(position, s.first)
		}
		if backwards {
			i -= 1
		} else {
			i = s.folded && s.after > i ? s.after : i + 1
		}
	}
	return -1
}

sticky_limit :: proc(
	height: f32,
	stride, heading, maximum: int,
) -> int {
	if heading <= 0 do return 1
	return clamp(
		(int(height) - stride) / heading,
		1,
		max(1, maximum),
	)
}

item_bounds :: proc(
	g: ^Section_Layout,
	rows: []Section,
	item, limit: int,
) -> (
	top, height: int,
) {
	if len(rows) == 0 || item < 0 do return
	s := &rows[section_at(rows, item, false)]
	offset := min(int(s.indent), max(0, limit - 1)) * g.heading
	top = s.top - offset + (item - s.first) / g.cols * g.stride
	height = g.stride + g.heading + offset
	return
}

// A cursor walks only visible headings and item ranges. Pass
// scratch space for the sticky stack, one slot per level.
Sections :: struct {
	layout:             ^Section_Layout,
	rows:               []Section,
	parents:            []int,
	at, scroll, bottom: int,
	area:               Rect,
	clip:               f32,
}

Section_Run :: struct {
	index:      int,
	heading:    Rect,
	clip_top:   f32,
	body:       Rect,
	first, end: int,
	top:        f32,
}

sections :: proc(
	g: ^Section_Layout,
	rows: []Section,
	area: Rect,
	scroll, bottom: int,
	stack: []int,
) -> (
	it: Sections,
) {
	it = {
		layout = g,
		rows   = rows,
		scroll = scroll,
		bottom = bottom,
		area   = area,
		clip   = area.y,
	}
	if len(rows) == 0 do return
	it.at = section_at(rows, scroll, true)
	n := 0
	for parent := rows[it.at].parent;
	    parent != 0 && n + 1 < len(stack);
	    parent = rows[parent - 1].parent {
		if rows[parent - 1].hidden do continue
		stack[n] = parent - 1
		n += 1
	}
	it.parents = stack[:n]
	return
}

next_section :: proc(it: ^Sections, run: ^Section_Run) -> bool {
	g := it.layout
	area := it.area
	for len(it.parents) > 0 || it.at < len(it.rows) {
		i := it.at
		if n := len(it.parents); n > 0 {
			i = it.parents[n - 1]
			it.parents = it.parents[:n - 1]
		} else {
			it.at += 1
		}
		s := &it.rows[i]
		if s.top >= it.bottom do break
		if s.hidden do continue
		after := s.after != 0 ? s.after : i + 1
		end :=
			after < len(it.rows) ? it.rows[after].top : g.total
		if end <= it.scroll do continue
		run^ = {
			index    = i,
			clip_top = it.clip,
		}
		y := min(
			max(area.y + f32(s.top - it.scroll), it.clip),
			area.y + f32(end - g.heading - it.scroll),
		)
		if g.heading > 0 && y + f32(g.heading) > it.clip {
			run.heading = {area.x, y, area.w, f32(g.heading)}
			it.clip = y + f32(g.heading)
		}
		if s.folded {
			it.at = after
		} else if s.after == 0 {
			offset := s.top + g.heading
			line := max(0, (it.scroll - offset) / g.stride)
			stop := max(
				0,
				(min(it.bottom, end) - offset + g.stride - 1) /
				g.stride,
			)
			run.first = min(s.end, s.first + line * g.cols)
			run.end = min(s.end, s.first + stop * g.cols)
			run.top =
				area.y +
				f32(offset + line * g.stride - it.scroll)
			run.body = {
				area.x,
				it.clip,
				area.w,
				max(0, area.y + area.h - it.clip),
			}
		}
		if run.heading.h > 0 || run.first < run.end do return true
	}
	return false
}

// Every visible heading has the same height. Subtract them
// from a cached pixel offset to obtain the first line of cells.
@(private)
grid_start :: #force_inline proc(
	g: ^Section_Layout,
	s: ^Section,
) -> int {
	return(
		(s.top - (int(s.number) - int(!s.hidden)) * g.heading) /
		g.stride \
	)
}

// Move a column through independent, partially filled rows.
// Two binary searches even for a jump across folded subtrees.
move_grid :: proc(
	g: ^Section_Layout,
	groups: []Section,
	selected, distance: int,
) -> int {
	if len(groups) == 0 || g.stride <= 0 do return -1
	total := (g.total - g.shown * g.heading) / g.stride
	if total <= 0 do return -1
	source := &groups[section_at(groups, selected, false)]
	line, column := 0, 0
	if !source.hidden &&
	   !source.folded &&
	   source.after == 0 &&
	   selected >= source.first &&
	   selected < source.end {
		line =
			grid_start(g, source) +
			(selected - source.first) / g.cols
		column = (selected - source.first) % g.cols
	}
	target := clamp(line + distance, 0, total - 1)
	first, end := 0, len(groups)
	for first < end {
		mid := first + (end - first) / 2
		if grid_start(g, &groups[mid]) <= target do first = mid + 1
		else do end = mid
	}
	s := &groups[first - 1]
	return min(
		s.first + (target - grid_start(g, s)) * g.cols + column,
		s.end - 1,
	)
}

// Keep a contents rail in sync with a scrolling list. Jumping does
// not change selection, and following yields to manual scrolling.
Section_Map :: struct {
	list:                      List,
	active, jump, destination: int,
}

jump_to_heading :: proc(
	ctx: ^Frame,
	nav: ^Section_Map,
	list: ^List,
	s: Section,
	g: ^Section_Layout,
	height, limit: int,
) {
	scroll_to(
		ctx,
		&list.motion,
		&list.scroll,
		heading_offset(s, g.heading, limit),
		g.total,
		height,
	)
	nav.jump, nav.destination = int(s.number), list.scroll
}

follow_heading :: proc(
	ctx: ^Frame,
	nav: ^Section_Map,
	list: ^List,
	groups: []Section,
	g: ^Section_Layout,
	r: Rect,
	limit, stride: int,
) -> int {
	if g.shown == 0 do return 0
	if nav.destination != list.scroll || nav.jump > g.shown do nav.jump = 0
	active := nav.jump
	if active == 0 do active = current_heading(groups, int(math.round(list.motion.current)), g.heading, limit)
	pointing, _ := hit_rect(ctx, r.x, r.y, r.w, r.h)
	if active > 0 &&
	   active != nav.active &&
	   !nav.list.motion.dragging &&
	   !pointing {
		nav.active = active
		top := (active - 1) * stride
		if top < nav.list.scroll ||
		   top + stride > nav.list.scroll + int(r.h) {
			target := top - (int(r.h) - stride) / 2
			scroll_to(
				ctx,
				&nav.list.motion,
				&nav.list.scroll,
				target,
				g.shown * stride,
				int(r.h),
			)
		}
	}
	return active
}
