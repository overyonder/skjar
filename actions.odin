package skjar

import "core:strings"
import "platform"

// Physical positions keep their order. None is the zero value of
// an unbound action. Accept and Cancel follow the active layout.
Button_Binding :: enum u8 {
	None,
	Up,
	Down,
	Left,
	Right,
	South,
	East,
	North,
	West,
	Previous,
	Next,
	Select,
	Start,
	Left_Stick,
	Right_Stick,
	Left_Trigger,
	Right_Trigger,
	Accept,
	Cancel,
}
#assert(int(Button_Binding.Accept) == len(Pad_Button) + 1)

Binding :: struct {
	key:       Key,
	modifiers: Modifiers,
	pad:       Button_Binding,
}

Actions :: struct($Action: typeid) {
	frame:    ^Frame,
	bindings: ^[Action]Binding,
}

actions :: #force_inline proc(
	f: ^Frame,
	bindings: ^[$A]Binding,
) -> Actions(A) {
	return {f, bindings}
}

@(private)
physical :: #force_inline proc(
	button: Button_Binding,
	layout: Pad_Layout,
) -> Pad_Button {
	if button == .Accept do return platform.pad_accept(layout)
	if button == .Cancel do return platform.pad_cancel(layout)
	return Pad_Button(int(button) - 1)
}

take_action :: #force_inline proc(
	a: Actions($A),
	action: A,
) -> bool {
	return take_binding(a.frame, a.bindings[action])
}

take_binding :: proc(f: ^Frame, b: Binding) -> bool {
	match := matches_key(f.input, b.key, b.modifiers)
	if match do f.input.consumed += {b.key}
	p := f.controller
	if p != nil && p.active && b.pad != .None {
		key := physical(b.pad, p.sample.layout)
		if key in p.sample.pressed && key not_in p.taken {
			p.taken += {key}
			if key == platform.pad_accept(p.sample.layout) &&
			   f.directions == &p.directions {
				if !p.directions.accept do return match
				p.directions.accept = false
			}
			return true
		}
	}
	return match
}

@(private)
KEY_NAMES := [Key]string {
	.None          = "",
	.Escape        = "Escape",
	.Enter         = "Enter",
	.Space         = "Space",
	.Backspace     = "Backspace",
	.Delete        = "Delete",
	.Tab           = "Tab",
	.Up            = "↑",
	.Down          = "↓",
	.Left          = "←",
	.Right         = "→",
	.Home          = "Home",
	.End           = "End",
	.Page_Up       = "PgUp",
	.Page_Down     = "PgDn",
	.Insert        = "Insert",
	.Shift         = "Shift",
	.Ctrl          = "Ctrl",
	.Alt           = "Alt",
	.Command       = "Cmd",
	.A             = "A",
	.B             = "B",
	.C             = "C",
	.D             = "D",
	.E             = "E",
	.F             = "F",
	.G             = "G",
	.H             = "H",
	.I             = "I",
	.J             = "J",
	.K             = "K",
	.L             = "L",
	.M             = "M",
	.N             = "N",
	.O             = "O",
	.P             = "P",
	.Q             = "Q",
	.R             = "R",
	.S             = "S",
	.T             = "T",
	.U             = "U",
	.V             = "V",
	.W             = "W",
	.X             = "X",
	.Y             = "Y",
	.Z             = "Z",
	.Num0          = "0",
	.Num1          = "1",
	.Num2          = "2",
	.Num3          = "3",
	.Num4          = "4",
	.Num5          = "5",
	.Num6          = "6",
	.Num7          = "7",
	.Num8          = "8",
	.Num9          = "9",
	.F1            = "F1",
	.F2            = "F2",
	.F3            = "F3",
	.F4            = "F4",
	.F5            = "F5",
	.F6            = "F6",
	.F7            = "F7",
	.F8            = "F8",
	.F9            = "F9",
	.F10           = "F10",
	.F11           = "F11",
	.F12           = "F12",
	.F13           = "F13",
	.F14           = "F14",
	.F15           = "F15",
	.F16           = "F16",
	.F17           = "F17",
	.F18           = "F18",
	.F19           = "F19",
	.F20           = "F20",
	.F21           = "F21",
	.F22           = "F22",
	.F23           = "F23",
	.F24           = "F24",
	.Plus          = "+",
	.Minus         = "-",
	.Comma         = ",",
	.Period        = ".",
	.Slash         = "/",
	.Backslash     = "\\",
	.Bracket_Left  = "[",
	.Bracket_Right = "]",
	.Semicolon     = ";",
	.Quote         = "'",
	.Grave         = "`",
}

// Single buttons return a static label. Chords use caller storage.
binding_label :: proc(
	f: ^Frame,
	b: Binding,
	buf: []u8,
) -> string {
	if p := f.controller;
	   p != nil && p.active && b.pad != .None {
		return platform.pad_label(
			p.sample.layout,
			physical(b.pad, p.sample.layout),
		)
	}
	if b.key == .None do return ""
	if b.modifiers == {} do return KEY_NAMES[b.key]
	if len(buf) < 40 do return ""
	builder := strings.builder_from_bytes(buf)
	if .Ctrl in b.modifiers do strings.write_string(&builder, "Ctrl+")
	if .Shift in b.modifiers do strings.write_string(&builder, "Shift+")
	if .Alt in b.modifiers do strings.write_string(&builder, "Alt+")
	if .Command in b.modifiers do strings.write_string(&builder, "Cmd+")
	strings.write_string(&builder, KEY_NAMES[b.key])
	return strings.to_string(builder)
}

hint :: proc(
	c: ^Layout,
	a: Actions($A),
	action: A,
	title: string,
	font: ^Font = nil,
) -> bool {
	buf: [40]u8 = ---
	name := binding_label(a.frame, a.bindings[action], buf[:])
	if name == "" do return false
	if c.axis == .Horizontal do return key_hint(c.f, &c.area, name, title, font)
	line := cell(c, 0, 32)
	return key_hint(c.f, &line, name, title, font)
}
