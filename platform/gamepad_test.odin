#+test
package platform

import "core:testing"

when ODIN_OS == .Darwin {
	import NS "vendor:darwin/AppKit"
	import GC "vendor:darwin/GameController"
}

// A tap in one poll interval must survive the release report.
// Hand off to another device without borrowing a held button
// from the first, then remove it with a queued event.
@(test)
pad_report_stream :: proc(t: ^testing.T) {
	stream: Pad_Stream
	when ODIN_OS == .Windows {
		centre: bool
		prev := xinput_report({wButtons = {.A}}, {}, &centre)
		testing.expect(t, prev.connected && prev.pressed == {})
		tap := xinput_report(
			{wButtons = {.X}, sThumbRX = 3000},
			prev,
			&centre,
		)
		publish_report(&stream, 0, tap, true)
		end := xinput_report(
			{sThumbRX = 32767, sThumbRY = 32767},
			tap,
			&centre,
		)
		publish_report(&stream, 0, end, true)
	} else when ODIN_OS == .Darwin {
		NS.scoped_autoreleasepool()
		controller :=
			GC.Controller.controllerWithExtendedGamepad()
		g := controller->extendedGamepad()
		g->buttonA()->setValue(1)
		prev := mac_report(controller, .Xbox, {})
		testing.expect(
			t,
			prev.connected &&
			prev.pressed == {} &&
			prev.held == {.South},
		)
		g->buttonA()->setValue(0)
		g->buttonX()->setValue(1)
		tap := mac_report(controller, .Xbox, prev)
		publish_report(&stream, 0, tap, true)
		g->buttonX()->setValue(0)
		stick := g->rightThumbstick()
		stick->xAxis()->setValue(1)
		stick->yAxis()->setValue(1)
		publish_report(
			&stream,
			0,
			mac_report(controller, .Xbox, tap),
			true,
		)
	} else {
		pad := Pad_Device {
				layout = .Xbox,
			}
		for &axis in pad.axes[4:6] do axis = {
			high  = 255,
			value = 128,
		}
		edges, ok := pad_events(
			-1,
			&pad,
			{{kind = 3, code = 3, value = 142}, {}},
		)
		testing.expect(t, ok && edges == {} && pad.scroll == {})
		events := []Pad_Event {
			{kind = 1, code = 0x133, value = 1},
			{},
			{kind = 3, code = 3, value = 255},
			{kind = 3, code = 4, value = 0},
			{kind = 1, code = 0x133, value = 0},
			{},
		}
		edges, ok = pad_events(-1, &pad, events)
		testing.expect(t, ok)
		publish_report(
			&stream,
			0,
			{
				layout = pad.layout,
				connected = true,
				held = pad.held,
				pressed = edges,
				scroll = pad.scroll,
			},
			true,
		)
	}
	a := stream.input
	testing.expect(
		t,
		a.held == {} &&
		a.pressed == {.West} &&
		a.scroll.x > 0.95 &&
		a.scroll.y < -0.95,
	)
	publish_report(
		&stream,
		1,
		{connected = true, layout = .DualShock},
		false,
	)
	testing.expect(t, stream.input == a)
	publish_report(
		&stream,
		1,
		{connected = true, layout = .Switch, pressed = {.East}},
		true,
	)
	b := stream.input
	testing.expect(
		t,
		b.scroll == {} &&
		b.pressed == {pad_accept(b.layout)} &&
		pad_label(b.layout, .East) == "A",
	)
	publish_report(&stream, 1, {}, false)
	testing.expect(t, stream.input == {})
}

when ODIN_OS == .Windows {
	// USB reports from both PlayStation generations place the
	// face bits at different offsets. The simple Switch report
	// uses a separate hat and two little-endian stick pairs.
	@(test)
	hid_pad_handoff :: proc(t: ^testing.T) {
		s: Pad_Stream
		for layout, slot in ([3]Pad_Layout{.DualShock, .DualSense, .Switch}) {
			pad := HID_Pad {
				layout = layout,
			}
			data: [64]byte
			button := layout == .DualShock ? 5 : 8
			if layout == .Switch {
				data[0], data[3] = 0x3f, 8
				for i in 0 ..< 4 do data[5 + 2 * i] = 128
			} else {
				data[0], data[button] = 1, 8
				for &axis in data[1:5] do axis = 128
			}
			seed, ok := hid_pad_report(&pad, data[:])
			testing.expect(
				t,
				ok && seed.held == {} && seed.scroll == {},
			)
			pad.last = seed
			if layout == .Switch {
				data[1], data[9], data[11] = 2, 255, 0
			} else {
				data[button] |= 0x20
				data[3], data[4] = 255, 0
			}
			next, valid := hid_pad_report(&pad, data[:])
			testing.expect(
				t,
				valid && publish_report(&s, slot, next, true),
			)
			testing.expect(
				t,
				s.input.pressed == {pad_accept(layout)} &&
				s.input.scroll.x > 0.95 &&
				s.input.scroll.y < -0.95,
			)
		}
	}
}
