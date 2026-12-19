package platform

Pad_Button  :: enum u8 {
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
}
Pad_Buttons :: bit_set[Pad_Button;u16]
Pad_Input   :: struct {
	held, pressed: Pad_Buttons,
	connected:     bool,
}

// Engage at 60% and release below 40%. A stick hovering near the
// threshold must not repeat a press. Hats reach the full range.
pad_axis :: proc(
	pos, width: i64,
	neg, posi: Pad_Button,
	previous: Pad_Buttons,
) -> (
	held: Pad_Buttons,
) {
	if width <= 0 do return
	if pos * 10 < -width * (neg in previous ? 4 : 6) do held += {neg}
	if pos * 10 > width * (posi in previous ? 4 : 6) do held += {posi}
	return
}
