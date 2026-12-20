package headless

// Keys describe the current keyboard layout. Only text commits insert
// characters. A repeat is an editing stroke, never another press edge.
Key :: enum u8 {
	None,
	Escape,
	Enter,
	Space,
	Backspace,
	Delete,
	Tab,
	Up,
	Down,
	Left,
	Right,
	Home,
	End,
	Page_Up,
	Page_Down,
	Insert,
	Shift,
	Ctrl,
	Alt,
	Command,
	A,
	B,
	C,
	D,
	E,
	F,
	G,
	H,
	I,
	J,
	K,
	L,
	M,
	N,
	O,
	P,
	Q,
	R,
	S,
	T,
	U,
	V,
	W,
	X,
	Y,
	Z,
	Num0,
	Num1,
	Num2,
	Num3,
	Num4,
	Num5,
	Num6,
	Num7,
	Num8,
	Num9,
	F1,
	F2,
	F3,
	F4,
	F5,
	F6,
	F7,
	F8,
	F9,
	F10,
	F11,
	F12,
	F13,
	F14,
	F15,
	F16,
	F17,
	F18,
	F19,
	F20,
	F21,
	F22,
	F23,
	F24,
	Plus,
	Minus,
	Comma,
	Period,
	Slash,
	Backslash,
	Bracket_Left,
	Bracket_Right,
	Semicolon,
	Quote,
	Grave,
}

Modifier  :: enum u8 {
	Ctrl,
	Shift,
	Alt,
	Command,
}
Modifiers :: bit_set[Modifier;u8]
Key_Set   :: bit_set[Key;u128]

// Offsets interleave key strokes and UTF-8 commits without a second
// copy of either. An explicit snapshot may also fill keys/text directly.
Stroke :: struct {
	offset:    u32,
	modifiers: Modifiers,
	repeat:    bool,
}

// Native windows supply these on demand. Read borrows UTF-8 until
// the next operation. A successful write owns a copy of the text.
Clipboard :: struct {
	user:  rawptr,
	read:  proc(user: rawptr) -> string,
	write: proc(user: rawptr, text: string) -> bool,
}

// A window owns this storage until close. Only input bursts beyond
// the inline capacity need the dynamic arrays.
Input_Buffer :: struct {
	clipboard: Clipboard,
	pending:   ^Input,
	keys:      [dynamic]Key,
	strokes:   [dynamic]Stroke,
	text:      [dynamic]u8,
	tabs:      [dynamic]Tab,
}

destroy_input_buffer :: proc(b: ^Input_Buffer) {
	delete(b.keys)
	delete(b.strokes)
	delete(b.text)
	delete(b.tabs)
	b^ = {}
}

/*
Pass one snapshot per frame. Call `reset_input` before
collecting more events to clear edge triggers while keeping
the pointer position and held buttons.
*/
Input :: struct {
	mouse_x:                f32, // pointer X in window pixels
	mouse_y:                f32, // pointer Y in window pixels
	press_x:                f32, // motion may follow a press before the next frame
	press_y:                f32,
	press_ctrl:             bool,
	release_x:              f32,
	release_y:              f32,
	context_x, context_y:   f32, // right button press
	context_pressed:        bool,
	scroll_x:               f32,
	scroll_y:               f32,     // vertical scroll delta (+down)
	direct_scroll:          bool,    // Finger and continuous axis events already carry precise movement
	keys:                   [16]Key, // key presses received this wake
	text_buf:               [64]u8,  // short UTF-8 commits
	strokes:                [16]Stroke,
	keys_held, consumed:    Key_Set,
	buffer:                 ^Input_Buffer,
	recorded:               u8,
	committed, overflow:    bool,
	alt_down, command_down: bool,
	key_pressed:            bool, // Includes keys with no navigation or text mapping
	key_count:              u8,   // valid entries in `keys`
	text_len:               u8,   // valid bytes in `text_buf`
	mouse_down:             bool, // left mouse button currently held
	mouse_pressed:          bool, // left button pressed this wake
	mouse_released:         bool, // left button released this wake
	mouse_inside:           bool, // pointer currently over surface
	zoom_steps:             int,  // Ctrl shortcuts captured before modifier release
	zoom_reset:             bool,
	ctrl_down:              bool, // Control modifier held
	shift_down:             bool, // Shift modifier held
}

/*
Resets one-shot edge fields on `input` before pumping the next
batch of OS events, keeping held coordinates and button states.

*Does not allocate*
*/
reset_input :: proc "contextless" (input: ^Input) {
	input.scroll_x, input.scroll_y = 0, 0
	input.context_pressed = false
	input.zoom_steps, input.zoom_reset = 0, false
	input.direct_scroll = false
	input.key_pressed = false
	input.recorded, input.consumed = 0, {}
	input.committed, input.overflow = false, false
	if b := input.buffer; b != nil {
		clear(&b.keys)
		clear(&b.strokes)
		clear(&b.text)
		clear(&b.tabs)
	}
	input.key_count = 0
	input.text_len = 0
	input.mouse_pressed = false
	input.mouse_released = false
}

/*
Returns the typed text slice accumulated during this wake.

*Does not allocate*
*/
input_text :: proc "contextless" (input: ^Input) -> string {
	if b := input.buffer; b != nil && len(b.text) != 0 do return string(b.text[:])
	return string(input.text_buf[:input.text_len])
}

/*
Returns the slice of logical key presses received this wake.

*Does not allocate*
*/
input_keys :: proc "contextless" (input: ^Input) -> []Key {
	if b := input.buffer; b != nil && len(b.keys) != 0 do return b.keys[:]
	return input.keys[:input.key_count]
}

modifiers :: #force_inline proc "contextless" (
	i: ^Input,
) -> (
	m: Modifiers,
) {
	if i.ctrl_down do m += {.Ctrl}
	if i.shift_down do m += {.Shift}
	if i.alt_down do m += {.Alt}
	if i.command_down do m += {.Command}
	return
}

stroke :: #force_inline proc "contextless" (
	i: ^Input,
	n: int,
) -> Stroke {
	if n < int(i.recorded) do return i.strokes[n]
	if b := i.buffer; b != nil && n < len(b.strokes) do return b.strokes[n]
	return Stroke{modifiers = modifiers(i)}
}

key_event :: proc(
	i: ^Input,
	k: Key,
	down: bool,
	repeat := false,
) {
	#partial switch k {
	case .Shift:
		i.shift_down = down
	case .Ctrl:
		i.ctrl_down = down
	case .Alt:
		i.alt_down = down
	case .Command:
		i.command_down = down
	}
	if !down {
		i.keys_held -= {k}
		return
	}
	i.key_pressed = true
	if k == .None do return
	s := Stroke {
		modifiers = modifiers(i),
		repeat    = repeat || k in i.keys_held,
	}
	i.keys_held += {k}
	record_key(edit_destination(i), k, s)
}

// Selection transfers can finish after a later keystroke. The platform
// holds only edits while it waits, so pointer and held state stay live.
@(private)
edit_destination :: #force_inline proc(i: ^Input) -> ^Input {
	when ODIN_OS == .Linux {
		if b := i.buffer; b != nil && b.pending != nil do return b.pending
	}
	return i
}

@(private)
record_key :: #force_inline proc(
	i: ^Input,
	k: Key,
	stroke_data: Stroke,
) {
	s := stroke_data
	s.offset = u32(len(input_text(i)))
	n := int(i.key_count)
	if n < len(i.keys) {
		i.keys[n], i.strokes[n] = k, s
		i.key_count += 1
		i.recorded = i.key_count
	} else if b := i.buffer; b != nil {
		if len(b.keys) == 0 {
			append(&b.keys, ..i.keys[:])
			append(&b.strokes, ..i.strokes[:])
		}
		append(&b.keys, k)
		append(&b.strokes, s)
		// Space for navigation across native bursts, outside the draw loop.
		if k == .Tab do append(&b.tabs, Tab{})
	} else do i.overflow = true
}

resume_edits :: proc(i: ^Input) {
	b := i.buffer
	if b == nil do return
	q := b.pending
	b.pending = nil
	if q == nil do return
	text := input_text(q)
	first := 0
	for k, n in input_keys(q) {
		s := stroke(q, n)
		end := int(s.offset)
		if end > first do commit_text(i, text[first:end])
		record_key(i, k, s)
		first = end
	}
	if first < len(text) do commit_text(i, text[first:])
	i.key_pressed |= q.key_count != 0
	i.overflow |= q.overflow
	reset_input(q)
}

commit_text :: proc(input: ^Input, text: string) -> bool {
	if text == "" do return true
	i := edit_destination(input)
	b := i.buffer
	if int(i.text_len) + len(text) <= len(i.text_buf) &&
	   (b == nil || len(b.text) == 0) {
		i.text_len += u8(copy(i.text_buf[i.text_len:], text))
	} else if b != nil {
		if len(b.text) == 0 do append(&b.text, ..i.text_buf[:i.text_len])
		append(&b.text, ..transmute([]u8)text)
	} else {
		i.overflow = true
		return false
	}
	i.committed = true
	return true
}

lose_focus :: proc(i: ^Input) {
	i.keys_held = {}
	i.ctrl_down, i.shift_down, i.alt_down, i.command_down =
		false, false, false, false
	if i.mouse_down {
		i.mouse_released, i.mouse_down = true, false
		i.release_x, i.release_y = i.mouse_x, i.mouse_y
	}
}
