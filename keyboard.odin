package skjar

import "headless"
import "platform"

Keyboard :: struct {
	open, upper, symbols: bool,
	row, column:          int,
}

@(private)
PAD_LETTERS := [4]string {
	"1234567890",
	"qwertyuiop",
	"asdfghjkl/",
	"zxcvbnm.-_",
}
@(private)
PAD_SYMBOLS := [4]string {
	"!@#$%^&*()",
	"[]{}<>+=:;",
	"\\|\"'`~?,./",
	"1234567890",
}

@(private)
key_char :: proc(k: ^Keyboard, row, col: int) -> u8 {
	if k.symbols do return PAD_SYMBOLS[row][col]
	c := PAD_LETTERS[row][col]
	if k.upper && c >= 'a' && c <= 'z' do c -= 'a' - 'A'
	return c
}


Keyboard_Event :: enum {
	Edit,
	Submit,
	Cancel,
}

// Synthetic strokes share the native editor's ordered stream and
// never leave a synthetic modifier or key held into the next frame.
tap :: proc(i: ^Input, key: Key) {
	if key == .None do return
	held := i.keys_held
	headless.key_event(i, key, true)
	i.keys_held = held
}

keyboard_input :: proc(
	k: ^Keyboard,
	i: ^Input,
	keys: Pad_Buttons,
	move: Key,
	accept, back: bool,
) -> Keyboard_Event {
	if back || .Start in keys {
		k^ = {}
		return .Cancel if back else .Submit
	}
	#partial switch move {
	case .Left:
		k.column = (k.column + 9) % 10
	case .Right:
		k.column = (k.column + 1) % 10
	case .Up:
		k.row = (k.row + 3) % 4
	case .Down:
		k.row = (k.row + 1) % 4
	}
	switch {
	case .Previous in keys:
		k.upper, k.symbols = !k.upper, false
	case .Next in keys:
		k.symbols = !k.symbols
	case .Left_Trigger in keys:
		tap(i, .Left)
	case .Right_Trigger in keys:
		tap(i, .Right)
	case .West in keys:
		tap(i, .Backspace)
	case .Right_Stick in keys:
		ctrl := i.ctrl_down
		i.ctrl_down = true
		tap(i, .A)
		i.ctrl_down = ctrl
		tap(i, .Backspace)
	case .North in keys, accept:
		ch := [1]u8{accept ? key_char(k, k.row, k.column) : ' '}
		headless.commit_text(i, string(ch[:]))
	}
	return .Edit
}

// Advance horizontally only when the key and its explanation both fit.
key_hint :: proc(
	f: ^Frame,
	r: ^Rect,
	name, action: string,
	font: ^Font = nil,
) -> bool {
	key := max(25, text_width(f, name, font) + 14)
	span := key + 7 + text_width(f, action, font)
	if span > r.w || r.h < 20 do return false
	h := min(24, r.h)
	keycap(f, {r.x, r.y + (r.h - h) / 2, key, h}, name, font)
	label(
		f,
		{r.x + key + 7, r.y, span - key - 6, r.h},
		action,
		f.theme.palette[.Text],
		font,
	)
	r.x += span + 21
	r.w = max(0, r.w - span - 21)
	return true
}

draw_keyboard :: proc(
	f: ^Frame,
	k: ^Keyboard,
	field: headless.Field,
	layout: Pad_Layout,
	font: ^Font = nil,
	key_font: ^Font = nil,
	hint_font: ^Font = nil,
) {
	w := min(f.width - 16, f32(694))
	step := min(f32(49), (f.height - 150) / 4)
	if w < 140 || step < 8 do return
	h := 135 + step * 4
	x, y := (f.width - w) / 2, f.height - h - 8
	backdrop(f, 91)
	panel(f, {x, y, w, h}, radius = 12, border = 1)
	left := x + 14
	caret: headless.Caret
	headless.set_caret(&caret, field.caret)
	entry(
		f,
		{left, y + 12, w - 28, 38},
		field.value,
		true,
		&caret,
		"",
		font,
		field.kind,
		limit = 0,
	)
	width := (w - 24) / 10
	for row in 0 ..< 4 {
		for col in 0 ..< 10 {
			on := row == k.row && col == k.column
			c := [1]u8{key_char(k, row, col)}
			a, b :=
				left +
				width * f32(col),
				y +
				60 +
				step * f32(row)
			r := Rect{a, b, width - 4, step - 4}
			rect(f, r, on ? .Accent : .Field, 6)
			label(
				f,
				r,
				string(c[:]),
				f.theme.palette[on ? .On_Accent : .Text],
				key_font,
				.Center,
			)
		}
	}
	hint :: proc(
		f: ^Frame,
		r: ^Rect,
		layout: Pad_Layout,
		key: Pad_Button,
		action: string,
		font: ^Font,
	) {
		key_hint(
			f,
			r,
			platform.pad_label(layout, key),
			action,
			font,
		)
	}
	r := Rect{left, y + h - 69, w - 26, 27}
	hint(f, &r, layout, .Start, "Done", hint_font)
	hint(f, &r, layout, .West, "Delete", hint_font)
	hint(f, &r, layout, .North, "Space", hint_font)
	hint(
		f,
		&r,
		layout,
		platform.pad_cancel(layout),
		"Close",
		hint_font,
	)
	hint(f, &r, layout, .Right_Stick, "Clear", hint_font)
	r = {left, r.y + 32, w - 26, 27}
	hint(
		f,
		&r,
		layout,
		.Previous,
		k.upper ? "abc" : "ABC",
		hint_font,
	)
	hint(
		f,
		&r,
		layout,
		.Next,
		k.symbols ? "Letters" : "Symbols",
		hint_font,
	)
	hint(f, &r, layout, .Left_Trigger, "←", hint_font)
	hint(f, &r, layout, .Right_Trigger, "→", hint_font)
	hint(
		f,
		&r,
		layout,
		platform.pad_accept(layout),
		"Type",
		hint_font,
	)
}
