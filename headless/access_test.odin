#+test
package headless

import "core:strings"
import "core:testing"

// Replay a form through a modal, at sizes where not all its
// controls fit, then activate each exposed control by its native
// handle. The focus, the scroll offset and the hit must agree.
@(test)
traverse_form :: proc(t: ^testing.T) {
	f: Frame
	defer destroy_frame(&f)
	f.reader = new_reader()
	defer destroy_reader(f.reader)
	constraints := [?]int{48, 92, 380}
	names := [?]string{"Account", "Language", "Password", "Volume", "Apply"}
	for height in constraints {
		pane: Scroll_Pane
		focus: Focus
		for name, index in names {
			for phase in 0..<3 {
				input: Input
				if phase == 0 do input.keys[0], input.key_count = .Tab, 1
				begin_frame(&f, &input, 220, f32(height), {})
				reader_frame(f.reader, "Settings", f.width, f.height, 1)
				d: Directions
				if !testing.expect(t, begin_traversal(&f, &d, &focus)) do return
				cover: Shield
				block_input(&f, &cover)
				covered := pressable(&f, 10, 2, 160, 28)
				restore_input(&f, &cover)
				testing.expect(t, !covered.pressed && !covered.focused)
				view, _, offset, _, _ := scroll_pane(&f, &pane, {0,0,220,f32(height)}, 160, len(names)*50)
				push_clip(&f, view.x, view.y, view.w, view.h)
				hit := -1
				for title, j in names {
					top := f32(j*50+2-offset)
					if title == "Password" {
						describe(&f, .Password, title, value = "private", caret = 7)
					} else {
						describe(&f, .Button, title)
					}
					if pressable(&f, 10, top, 160, 28).pressed do hit = j
					disabled := pressable(&f, 10, top+30, 160, 16, enabled = false)
					testing.expect(t, !disabled.pressed)
				}
				pop_clip(&f)
				ring := end_directions(&f)
				if ring.h > 0 do read_focus(&f, ring)
				publish_reader(f.reader)
				testing.expect_value(t, hit, phase == 2 ? index : -1)
				s := &f.reader.public
				testing.expect(t, !strings.contains(string(s.words[:]), "private"))
				if phase != 1 do continue
				if !testing.expect(t, s.focus > 1 && s.focus < len(s.items)) do return
				n := s.items[s.focus]
				testing.expect_value(t, phrase(s, n.title), name)
				testing.expect(t, n.bounds == ring && n.bounds.h == 28)
				if n.role == .Password do testing.expect(t, n.value == {} && n.caret == 0)
				testing.expect(t, request(f.reader, s.focus, n.serial, .Press))
			}
		}
	}
}

// Hold the first handle over a modal transition and back again.
// A queued press must not leak through either transition, even
// when the foreground reuses the label and exact same rectangle.
@(test)
retained_handles :: proc(t: ^testing.T) {
	f: Frame
	defer destroy_frame(&f)
	f.reader = new_reader()
	defer destroy_reader(f.reader)
	input: Input
	kept, prior: u64
	for step in 0..<6 {
		begin_frame(&f, &input, 220, 120, {})
		reader_frame(f.reader, "Archive", f.width, f.height, 1)
		if step == 1 {
			shield: Shield
			block_input(&f, &shield)
			restore_input(&f, &shield)
		}
		if step >= 3 do f.reader.build.scope[0] = 2
		hit := read_button(&f, {10,10,80,32}, step < 4 ? "Continue" : "Return")
		testing.expect_value(t, hit, step == 5)
		publish_reader(f.reader)
		id := f.reader.public.items[2].serial
		if step == 0 do kept = id
		if step > 0 do testing.expect(t, !request(f.reader, 2, kept, .Press))
		if step != 5 do testing.expect(t, request(f.reader, 2, id, .Press))
		if step == 4 do testing.expect(t, !request(f.reader, 2, prior, .Press))
		prior = id
	}

	// Submit in the middle of drawing the replacement, when
	// the old scene is still the latest the client can see.
	for step in 0..<3 {
		begin_frame(&f, &input, 220, 120, {})
		reader_frame(f.reader, "Archive", f.width, f.height, 1)
		f.reader.build.scope[0] = 2
		describe(&f, step == 1 ? .Check : .Button, "Return")
		testing.expect(t, !pressable(&f, 10, 10, 80, 32).pressed)
		if step == 1 do testing.expect(t, request(f.reader, 2, f.reader.public.items[2].serial, .Press))
		publish_reader(f.reader)
		if step == 0 do testing.expect(t, request(f.reader, 2, f.reader.public.items[2].serial, .Press))
	}
}
