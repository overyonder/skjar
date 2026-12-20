package headless

// One draft regardless of row count. The caller owns the bytes and
// the model. Committed text stays valid until the next edit begins.
Cell_Editor :: struct {
	draft:             []u8,
	used, row, column: int,
	caret:             Caret,
	editing, focused:  bool,
}

Cell_Edit :: struct {
	row, column:   int,
	value:         string,
	changed, full: bool,
}

finish_cell :: proc(
	e: ^Cell_Editor,
	row: int,
	value: string,
) -> Cell_Edit {
	e.editing = false
	e.caret.dragging = false
	next := string(e.draft[:e.used])
	return {row, e.column, next, next != value, false}
}

// Skip hidden columns. The table decides how to paint the active cell.
grid_keys :: proc(
	input: ^Input,
	list: ^List,
	cols: ^Columns($C),
	values: [][C]string,
	e: ^Cell_Editor,
	stride: int,
	height: f32,
) -> (
	result: Cell_Edit,
) {
	if e.row != list.selected do e.editing = false
	if len(values) == 0 ||
	   list.selected < 0 ||
	   list.selected >= len(values) {
		e.editing = false
		if len(values) == 0 do return
		list.selected = 0
	}
	if e.column < 0 ||
	   e.column >= len(C) ||
	   cols.width[C(e.column)] <= 0 {
		e.editing = false
		e.column = 0
		for e.column < len(C) && cols.width[C(e.column)] <= 0 do e.column += 1
		if e.column == len(C) do return
	}
	if !e.focused do return
	if e.editing {
		action := edit_input(input, e.draft, &e.used, &e.caret)
		result.full = action.full
		if action.cancelled do e.editing = false
		if !action.submitted do return
		result = finish_cell(
			e,
			list.selected,
			values[list.selected][C(e.column)],
		)
		if action.submitted_by != .Tab do return
	}
	for key, at in input_keys(input) {
		#partial switch key {
		case .Left, .Right, .Tab:
			step :=
				key == .Left || key == .Tab && .Shift in stroke(input, at).modifiers ? -1 : 1
			for col := e.column + step;
			    col >= 0 && col < len(C);
			    col += step {
				if cols.width[C(col)] > 0 {
					e.column = col
					break
				}
			}
		case .Escape:
			e.focused = false
		case .Enter:
			if result.changed do return
			value := values[list.selected][C(e.column)]
			if len(value) > len(e.draft) {
				result.full = true
				return
			}
			e.row = list.selected
			e.used = copy(e.draft, value)
			e.caret = {
				at    = e.used,
				ready = true,
			}
			e.editing = true
			return
		case:
			move(list, key, len(values), stride, height)
		}
	}
	return
}
