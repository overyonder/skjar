package skjar

import "headless"

Modifier  :: headless.Modifier
Modifiers :: headless.Modifiers
Shortcut  :: struct {
	modifier: Modifier,
	key:      Key,
}

pressed :: #force_inline proc(f: ^Frame, key: Key) -> bool {
	return headless.pressed(f.input, key)
}

held :: #force_inline proc(f: ^Frame, key: Key) -> bool {
	i := f.input
	#partial switch key {
	case .Shift:
		return i.shift_down
	case .Ctrl:
		return i.ctrl_down
	case .Alt:
		return i.alt_down
	case .Command:
		return i.command_down
	}
	return key in i.keys_held
}

shortcut :: proc(f: ^Frame, combination: Shortcut) -> bool {
	return matches_key(
		f.input,
		combination.key,
		{combination.modifier},
	)
}

@(private)
matches_key :: #force_inline proc(
	i: ^Input,
	key: Key,
	mods: Modifiers,
) -> bool {
	if key == .None || key in i.consumed do return false
	for k, n in headless.input_keys(i) {
		if k != key do continue
		s := headless.stroke(i, n)
		if !s.repeat && s.modifiers == mods do return true
	}
	return false
}

Pointer_State :: struct {
	position, scroll:        [2]f32,
	left:                    struct {
		pressed, held, released: bool,
	},
	inside, context_pressed: bool,
}

mouse :: #force_inline proc(f: ^Frame) -> Pointer_State {
	i := f.input
	return {
		{i.mouse_x, i.mouse_y},
		{i.scroll_x, i.scroll_y},
		{i.mouse_pressed, i.mouse_down, i.mouse_released},
		i.mouse_inside,
		i.context_pressed,
	}
}
