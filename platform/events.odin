package platform

import "../headless"
import "core:unicode/utf8"

Key_Down :: struct {
	key:       headless.Key,
	modifiers: headless.Modifiers,
	repeat:    bool,
}

Key_Up :: struct {
	key:       headless.Key,
	modifiers: headless.Modifiers,
}

Text_Input     :: struct {
	text: string,
}
Composition    :: struct {
	text: string,
}
Files_Dropped  :: struct {
	paths: []string,
}
Close_Request  :: struct {}
Focus_Changed  :: struct {
	focused: bool,
}
Pointer_Moved  :: struct {
	position: [2]f32,
}
Button         :: enum u8 {
	Left,
	Right,
	Middle,
}
Pointer_Button :: struct {
	position: [2]f32,
	button:   Button,
	down:     bool,
}
Scrolled       :: struct {
	delta: [2]f32,
}
Resized        :: struct {
	size:  [2]u32,
	scale: u32,
}

Event_Data :: union {
	Key_Down,
	Key_Up,
	Text_Input,
	Composition,
	Files_Dropped,
	Close_Request,
	Focus_Changed,
	Pointer_Moved,
	Pointer_Button,
	Scrolled,
	Resized,
}

Listener :: #type proc(win: ^Window, data: Event_Data)

// Enable native file drops and preedit reporting only for event readers.
listen :: proc(win: ^Window, listener: Listener) {
	win.listener = listener
	when ODIN_OS == .Linux {
		if win.native.x11.open {
			accept_x11_files(&win.native.x11, listener != nil)
			if listener != nil do listen_x11(win)
		}
	} else when ODIN_OS == .Windows {
		accept_files(win, listener != nil)
	}
}

// A thread can dispatch messages for another window while it waits.
// Bind the sink for the window's lifetime, independently of rendering.
bind_input :: proc(win: ^Window, input: ^headless.Input) {
	win.input = input
	if input == nil do return
	input.buffer = &win.input_storage
	when ODIN_OS == .Linux {
		if input.buffer.pending != nil && win.native.queue.start == {} do headless.resume_edits(input)
	}
}

@(private)
key_event :: proc(
	win: ^Window,
	k: headless.Key,
	down: bool,
	repeat := false,
) {
	i := win.input
	if i == nil do return
	repeated := repeat || k in i.keys_held
	headless.key_event(i, k, down, repeated)
	win.needs_redraw = true
	if win.listener != nil {
		mods := headless.modifiers(i)
		if down do win.listener(win, Key_Down{k, mods, repeated})
		else do win.listener(win, Key_Up{k, mods})
	}
}

@(private)
commit_text :: proc(win: ^Window, text: string) {
	if text == "" || win.input == nil do return
	headless.commit_text(win.input, text)
	win.needs_redraw = true
	if win.listener != nil do win.listener(win, Text_Input{text})
}

@(private)
commit_rune :: proc(win: ^Window, ch: rune) {
	if ch < 32 || ch == 127 do return
	bytes, n := utf8.encode_rune(ch)
	commit_text(win, string(bytes[:n]))
}

@(private)
keyboard_focus :: proc(win: ^Window, focused: bool) {
	win.focused = focused
	if !focused do cancel_touch(win)
	when ODIN_OS == .Linux {
		if !focused do abort_paste(win)
	}
	if !focused && win.input != nil do headless.lose_focus(win.input)
	win.needs_redraw = true
	if win.listener != nil do win.listener(win, Focus_Changed{focused})
}

@(private)
close_request :: proc(win: ^Window) {
	win.should_close = true
	if win.listener != nil do win.listener(win, Close_Request{})
}

@(private)
character_key :: proc(ch: rune) -> headless.Key {
	if ch >= 'a' && ch <= 'z' do return headless.Key(int(headless.Key.A) + int(ch - 'a'))
	if ch >= 'A' && ch <= 'Z' do return headless.Key(int(headless.Key.A) + int(ch - 'A'))
	if ch >= '0' && ch <= '9' do return headless.Key(int(headless.Key.Num0) + int(ch - '0'))
	switch ch {
	case ' ':
		return .Space
	case '=', '+':
		return .Plus
	case '-':
		return .Minus
	case ',':
		return .Comma
	case '.':
		return .Period
	case '/':
		return .Slash
	case '\\':
		return .Backslash
	case '[':
		return .Bracket_Left
	case ']':
		return .Bracket_Right
	case ';':
		return .Semicolon
	case '\'':
		return .Quote
	case '`':
		return .Grave
	}
	return .None
}

@(private)
resized :: proc(win: ^Window) {
	win.resized, win.needs_redraw = true, true
	if win.listener != nil do win.listener(win, Resized{{win.width, win.height}, win.scale})
}

@(private)
motion_event :: #force_inline proc(win: ^Window) {
	win.needs_redraw = true
	if win.listener != nil {
		i := win.input
		win.listener(win, Pointer_Moved{{i.mouse_x, i.mouse_y}})
	}
}

@(private)
button_event :: proc(
	win: ^Window,
	button: Button,
	down, ctrl: bool,
) {
	i := win.input
	if i == nil do return
	if button == .Left {
		if down && !i.mouse_down {
			i.press_x, i.press_y = i.mouse_x, i.mouse_y
			i.press_ctrl, i.mouse_pressed = ctrl, true
		} else if !down && i.mouse_down {
			i.release_x, i.release_y = i.mouse_x, i.mouse_y
			i.mouse_released = true
		}
		i.mouse_down = down
	} else if button == .Right && down {
		i.context_x, i.context_y = i.mouse_x, i.mouse_y
		i.context_pressed = true
	}
	win.needs_redraw = true
	if win.listener != nil do win.listener(win, Pointer_Button{{i.mouse_x, i.mouse_y}, button, down})
}

@(private)
scroll_event :: #force_inline proc(
	win: ^Window,
	delta: [2]f32,
) {
	i := win.input
	i.scroll_x += delta.x
	i.scroll_y += delta.y
	win.needs_redraw = true
	if win.listener != nil do win.listener(win, Scrolled{delta})
}
