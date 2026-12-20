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

// Positions are physical. Only the displayed labels and the
// accept/cancel convention depend on the reporting device.
Pad_Layout :: enum u8 {
	Generic,
	Xbox,
	DualShock,
	DualSense,
	Switch,
	Numbered,
}

// Axes are independent of the digital navigation thresholds. Both
// sticks use screen coordinates, triggers run from released to full.
Pad_Axes :: struct {
	left_stick, right_stick: [2]f32,
	triggers:                [2]f32,
}

Pad_Input :: struct {
	using axes:    Pad_Axes,
	device:        int, // non-zero while connected, changes on takeover
	held, pressed: Pad_Buttons,
	connected:     bool,
	layout:        Pad_Layout,
	scroll:        [2]f32, // right stick, positive right/down
}

pad_accept :: proc(layout: Pad_Layout) -> Pad_Button {
	return layout == .Switch ? .East : .South
}

pad_cancel :: proc(layout: Pad_Layout) -> Pad_Button {
	return layout == .Switch ? .South : .East
}

// Same order as Pad_Button. The switchable labels also cover
// the two centre buttons and both pairs of shoulders.
@(private)
PAD_LABELS := [Pad_Layout][len(Pad_Button)]string {
	.Numbered  = {
		"↑",
		"↓",
		"←",
		"→",
		"B1",
		"B2",
		"B4",
		"B3",
		"B5",
		"B6",
		"B9",
		"B10",
		"B11",
		"B12",
		"B7",
		"B8",
	},
	.Generic   = {
		"↑",
		"↓",
		"←",
		"→",
		"South",
		"East",
		"North",
		"West",
		"LB",
		"RB",
		"Select",
		"Start",
		"L3",
		"R3",
		"LT",
		"RT",
	},
	.Xbox      = {
		"↑",
		"↓",
		"←",
		"→",
		"A",
		"B",
		"Y",
		"X",
		"LB",
		"RB",
		"View",
		"Menu",
		"LS",
		"RS",
		"LT",
		"RT",
	},
	.DualShock = {
		"↑",
		"↓",
		"←",
		"→",
		"×",
		"○",
		"△",
		"□",
		"L1",
		"R1",
		"Share",
		"Options",
		"L3",
		"R3",
		"L2",
		"R2",
	},
	.DualSense = {
		"↑",
		"↓",
		"←",
		"→",
		"×",
		"○",
		"△",
		"□",
		"L1",
		"R1",
		"Create",
		"Options",
		"L3",
		"R3",
		"L2",
		"R2",
	},
	.Switch    = {
		"↑",
		"↓",
		"←",
		"→",
		"B",
		"A",
		"X",
		"Y",
		"L",
		"R",
		"−",
		"+",
		"L3",
		"R3",
		"ZL",
		"ZR",
	},
}

pad_label :: proc(
	layout: Pad_Layout,
	btn: Pad_Button,
) -> string {
	return PAD_LABELS[layout][int(btn)]
}

// USB IDs are also exposed by the Bluetooth input drivers.
pad_layout :: proc(vendor, product: u16) -> Pad_Layout {
	switch vendor {
	case 0x045e:
		return .Xbox
	case 0x054c:
		switch product {
		case 0x05c4, 0x09cc, 0x0ba0:
			return .DualShock
		case 0x0ce6, 0x0df2:
			return .DualSense
		}
	case 0x057e:
		if product == 0x2009 || product == 0x200e do return .Switch
	}
	return .Generic
}

// Rescale outside the dead zone. Quantising to 32 speeds
// keeps small ADC fluctuations from waking an idle window.
pad_scroll :: proc(pos, width: i64) -> f32 {
	if width <= 0 do return 0
	zone := width * 27 / 100
	speed := clamp(
		(abs(pos) - zone) * 32 / (width - zone),
		0,
		32,
	)
	return f32(pos < 0 ? -speed : speed) / 32
}

// Keep the last active device, never the union of held
// buttons across players. Accumulate taps between frames.
Pad_Stream :: struct {
	input: Pad_Input,
	owner: int,
}

publish_report :: proc(
	s: ^Pad_Stream,
	slot: int,
	report: Pad_Input,
	take_over: bool,
) -> bool {
	next := report
	if next.connected do next.device = slot + 1
	if slot != s.owner {
		if s.input.connected && !take_over do return false
		s.owner = slot
	} else if next.connected {
		next.pressed += s.input.pressed
	}
	// Keep the latest analogue sample for games. Only a deliberate
	// change warrants an extra frame in an otherwise idle application.
	old := s.input
	s.input = next
	if old.axes != next.axes {
		if pad_moved(old.axes, next.axes) do return true
		old.axes = next.axes
	}
	return old != next
}

@(private)
normal_axis :: #force_inline proc(v, span: i64) -> f32 {
	if span <= 0 do return 0
	return clamp(f32(v) / f32(span), -1, 1)
}

@(private)
pad_moved :: proc(a, b: Pad_Axes) -> bool {
	for i in 0 ..< 2 {
		if pad_scroll(i64(a.left_stick[i] * 32768), 32768) !=
			   pad_scroll(
				   i64(b.left_stick[i] * 32768),
				   32768,
			   ) ||
		   int(a.triggers[i] * 32) != int(b.triggers[i] * 32) {
			return true
		}
	}
	return false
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
