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
Pointer_Button :: struct {
	position: [2]f32,
	button:   enum {
		Left,
		Right,
		Middle,
	},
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

// A thread can dispatch messages for another window while it waits.
// Bind the sink for the window's lifetime, independently of rendering.
bind_input :: proc(win: ^Window, input: ^headless.Input) {
	win.input = input
	if input != nil do input.buffer = &win.input_storage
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
