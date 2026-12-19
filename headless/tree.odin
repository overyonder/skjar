package headless

import "core:slice"

// One run covers adjacent siblings. Closed subtrees have no entries,
// and an expanded branch with a million leaves needs just one run.
// Levels are consecutive starting at zero, followed by the leaves.
Tree :: struct($Level: typeid) {
	open:        [len(Level)][dynamic]int,
	using index: Tree_Index,
}

Tree_Index :: struct {
	runs:    [dynamic]Tree_Run,
	count:   int,
	visible: [][dynamic]u32,
}

Tree_Run :: struct {
	depth, first, row, parent: int,
}

destroy_tree :: proc(tree: ^Tree($L)) {
	for ids in tree.open do delete(ids)
	delete(tree.runs)
	tree^ = {}
}

tree_range :: proc(
	t: ^Tree_Index,
	depth, first, end: int,
) -> (
	int,
	int,
) {
	if t.visible == nil do return first, end
	items := t.visible[depth][:]
	left, _ := slice.binary_search(items, u32(first))
	right, _ := slice.binary_search(items, u32(end))
	return left, right
}

@(private)
append_siblings :: proc(
	t: ^Tree_Index,
	depth, first, end, parent: int,
) {
	if first >= end do return
	append(&t.runs, Tree_Run{depth, first, t.count, parent})
	t.count += end - first
}

// Only called when changing the data, filter or expansion state.
// The model supplies a half-open child interval for each expanded ID.
@(private)
tree_children :: proc(
	t: ^Tree($L),
	source: $T,
	$bounds: proc(src: T, level: L, id: int) -> (int, int),
	depth, first, end, parent: int,
) {
	start, stop := tree_range(t, depth, first, end)
	if start >= stop do return
	if depth < len(L) {
		open := t.open[depth][:]
		left, _ := slice.binary_search(open, first)
		for id in open[left:] {
			if id >= end do break
			at := id
			if t.visible != nil {
				found: bool
				at, found = slice.binary_search(
					t.visible[depth][:],
					u32(id),
				)
				if !found do continue
			}
			append_siblings(t, depth, start, at + 1, parent)
			start = at + 1
			lo, hi := bounds(source, L(depth), id)
			tree_children(
				t,
				source,
				bounds,
				depth + 1,
				lo,
				hi,
				t.count - 1,
			)
		}
	}
	append_siblings(t, depth, start, stop, parent)
}

// A filter borrows sorted IDs per level, including the leaf level.
// A flat result skips the hierarchy and shows only matching leaves.
index_tree :: proc(
	t: ^Tree($L),
	source: $T,
	roots: int,
	$bounds: proc(src: T, level: L, id: int) -> (int, int),
	visible: [][dynamic]u32 = nil,
	flat := false,
) {
	assert(visible == nil || len(visible) == len(L) + 1)
	clear(&t.runs)
	t.count, t.visible = 0, visible
	if flat {
		append_siblings(
			t,
			len(L),
			0,
			visible == nil ? roots : len(visible[len(L)]),
			-1,
		)
		return
	}
	tree_children(t, source, bounds, 0, 0, roots, -1)
}

// A cursor starting at -1 needs only one binary search per viewport.
// Call without it for a random seek.
tree_at :: proc(
	t: ^Tree_Index,
	row: int,
	cursor: ^int = nil,
) -> (
	depth, id, parent: int,
) {
	assert(row >= 0 && row < t.count)
	at := cursor != nil ? cursor^ : -1
	if at < 0 ||
	   at >= len(t.runs) ||
	   t.runs[at].row > row ||
	   at + 2 < len(t.runs) && t.runs[at + 2].row <= row {
		at = 0
		end := len(t.runs)
		for end - at > 1 {
			mid := (at + end) / 2
			if t.runs[mid].row > row do end = mid
			else do at = mid
		}
	} else if at + 1 < len(t.runs) && t.runs[at + 1].row <= row do at += 1
	if cursor != nil do cursor^ = at
	run := t.runs[at]
	id = run.first + row - run.row
	if t.visible != nil do id = int(t.visible[run.depth][id])
	return run.depth, id, run.parent
}

tree_open :: proc(t: ^Tree($L), depth, id: int) -> bool {
	if depth >= len(L) do return false
	_, found := slice.binary_search(t.open[depth][:], id)
	return found
}

toggle_branch :: proc(t: ^Tree($L), row: int) -> bool {
	depth, id, _ := tree_at(t, row)
	if depth == len(L) do return false
	ids := &t.open[depth]
	at, found := slice.binary_search(ids[:], id)
	if found do ordered_remove(ids, at)
	else do inject_at(ids, at, id)
	return true
}

tree_key :: proc(
	t: ^Tree($L),
	key: Key,
	row: int,
) -> (
	next: int,
	toggle, handled: bool,
) {
	if row < 0 || row >= t.count do return row, false, false
	depth, id, parent := tree_at(t, row)
	#partial switch key {
	case .Left:
		if tree_open(t, depth, id) do return row, true, true
		if parent >= 0 do return parent, false, true
	case .Right:
		if depth == len(L) do return row, false, true
		if !tree_open(t, depth, id) do return row, true, true
		if row + 1 < t.count {
			_, _, p := tree_at(t, row + 1)
			if p == row do return row + 1, false, true
		}
	case .Enter, .Space:
		return row, depth < len(L), depth < len(L)
	case:
		return row, false, false
	}
	return row, false, true
}
