package headless

// The labels are borrowed for a single call. Keep only the filtered
// indices. Empty searches address the original collection directly.
Picker :: struct {
	list:         List,
	caret:        Caret,
	open, browse: bool,
	indices:      [dynamic]int,
	query:        [dynamic]u8,
	source:       rawptr,
	count:        int,
	revision:     u64,
}

destroy_picker :: proc(p: ^Picker) {
	delete(p.indices)
	delete(p.query)
	p^ = {}
}

// Options can be strings or user records with title and detail fields.
choice_text :: #force_inline proc(
	v: ^$T,
) -> (
	title, detail: string,
) {
	when T == string {
		return v^, ""
	} else {
		return v.title, v.detail
	}
}

// Change revision when modifying labels in place.
filter_choices :: proc(
	p: ^Picker,
	items: []$T,
	query: string,
	revision: u64 = 0,
) -> int {
	previous := string(p.query[:])
	if previous == "" && query == "" do return len(items)
	data := rawptr(raw_data(items))
	if previous != query ||
	   p.source != data ||
	   p.count != len(items) ||
	   p.revision != revision {
		p.source, p.count, p.revision =
			data, len(items), revision
		clear(&p.query)
		clear(&p.indices)
		p.list = {}
		if query == "" do return len(items)
		append(&p.query, ..transmute([]u8)query)
		for &item, i in items {
			title, detail := choice_text(&item)
			if matches(title, query) || matches(detail, query) do append(&p.indices, i)
		}
	}
	return len(p.indices)
}

choice_index :: #force_inline proc(
	p: ^Picker,
	row: int,
) -> int {
	return len(p.query) == 0 ? row : p.indices[row]
}

// Home and End belong to an active editor. Up and Down navigate
// its suggestions without moving the caret or modifying the text.
choice_keys :: proc(
	i: ^Input,
	list: ^List,
	count, stride: int,
	height: f32,
	editing := false,
) -> (
	accept: bool,
) {
	if count <= 0 do return false
	list.selected = clamp(list.selected, 0, count - 1)
	for key in input_keys(i) {
		if editing && (key == .Home || key == .End) do continue
		if key == .Enter || !editing && key == .Space do accept = true
		move(list, key, count, stride, height)
	}
	return
}
