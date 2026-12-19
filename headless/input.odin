package headless

/*
Logical navigation, editing, and shortcut keys emitted into
`Input.keys`. Printable ASCII arrives separately in
`Input.text_buf`.
*/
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
	A,
	F,
	F5,
}

/*
Pass one snapshot per frame. Call `reset_input` before
collecting more events to clear edge triggers while keeping
the pointer position and held buttons.
*/
Input :: struct {
	mouse_x:              f32, // pointer X in window pixels
	mouse_y:              f32, // pointer Y in window pixels
	press_x:              f32, // motion may follow a press before the next frame
	press_y:              f32,
	press_ctrl:           bool,
	release_x:            f32,
	release_y:            f32,
	context_x, context_y: f32, // right button press
	context_pressed:      bool,
	scroll_x:             f32,
	scroll_y:             f32,     // vertical scroll delta (+down)
	direct_scroll:        bool,    // Finger and continuous axis events already carry precise movement
	keys:                 [16]Key, // key presses received this wake
	text_buf:             [64]u8,  // typed ASCII bytes this wake
	key_pressed:          bool,    // Includes keys with no navigation or text mapping
	key_count:            u8,      // valid entries in `keys`
	text_len:             u8,      // valid bytes in `text_buf`
	mouse_down:           bool,    // left mouse button currently held
	mouse_pressed:        bool,    // left button pressed this wake
	mouse_released:       bool,    // left button released this wake
	mouse_inside:         bool,    // pointer currently over surface
	zoom_steps:           int,     // Ctrl shortcuts captured before modifier release
	zoom_reset:           bool,
	ctrl_down:            bool, // Control modifier held
	shift_down:           bool, // Shift modifier held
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
	return string(input.text_buf[:input.text_len])
}

/*
Returns the slice of logical key presses received this wake.

*Does not allocate*
*/
input_keys :: proc "contextless" (input: ^Input) -> []Key {
	return input.keys[:input.key_count]
}
