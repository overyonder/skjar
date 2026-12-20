#+test
package headless

import "core:testing"

// Follow one control through two-axis scrolling, a modal and
// return. Recycled visible cells must not inherit an activation.
@(test)
direction_replay :: proc(t: ^testing.T) {
	frame: Frame
	defer destroy_frame(&frame)
	grid, dialog: Focus
	sheet: Scroll_Pane
	hits, covered := 0, 0
	start: Focus
	for frame_number in 0 ..< 10 {
		modal := frame_number == 4 || frame_number == 5
		d := Directions {
			focus = modal ? &dialog : &grid,
		}
		switch frame_number {
		case 1:
			d.move = .Right
		case 2:
			d.move = .Down
		case 3:
			d.scroll = {17, 15}
		case 5, 6, 8:
			d.accept = true
		case 7:
			d.scroll = {300, 200}
		}
		begin_frame(&frame, nil, 500, 400, {})
		begin_directions(&frame, &d)
		shield: Shield
		if modal do block_input(&frame, &shield)
		r, dx, dy, _, _ := scroll_pane(
			&frame,
			&sheet,
			{0, 0, 250, 200},
			800,
			500,
		)
		push_clip(&frame, r.x, r.y, r.w, r.h)
		for y in 0 ..< 10 {
			for x in 0 ..< 10 {
				left, top := f32(x * 80 - dx), f32(y * 50 - dy)
				if x == 0 && y == 0 {
					pressable(
						&frame,
						left,
						top,
						36,
						35,
						enabled = false,
					)
				}
				if pressable(&frame, left, top, 70, 45).pressed {
					testing.expect(
						t,
						frame_number == 6 && x == 1 && y == 1,
					)
					hits += 1
				}
			}
		}
		pop_clip(&frame)
		if modal {
			restore_input(&frame, &shield)
			if pressable(&frame, 60, 70, 150, 40).pressed do covered += 1
		}
		ring := end_directions(&frame)
		switch frame_number {
		case 2:
			testing.expect(t, ring == Rect{80, 50, 70, 45})
			start = grid
		case 3, 6:
			testing.expect(t, ring == Rect{63, 35, 70, 45})
		case 4, 5:
			testing.expect(t, ring == Rect{60, 70, 150, 40})
		case 7, 8:
			testing.expect(t, ring == {})
			testing.expect(t, d.marker == Rect{0, 0, 5, 5})
		case 9:
			testing.expect(t, ring.w == 70 && ring.h == 45)
		}
		if frame_number >= 2 do testing.expect(t, same_control(start, grid))
	}
	testing.expect(t, hits == 1 && covered == 1)
}

// A focused slider consumes only its own axis. Cross-axis motion
// reaches the next track without changing the current value.
@(test)
direction_tracks :: proc(t: ^testing.T) {
	frame: Frame
	defer destroy_frame(&frame)
	focus: Focus
	values: [2]int
	for key in ([?]Key{.None, .Right, .Right, .Down, .Left, .Up, .Left}) {
		d := Directions {
			focus = &focus,
			move  = key,
		}
		begin_frame(&frame, nil, 500, 400, {})
		begin_directions(&frame, &d)
		for &value, i in values {
			value += direction_adjust(
				&frame,
				{10, 10 + f32(i) * 40, 190, 30},
				.Horizontal,
			)
		}
		pressable(&frame, 215, 10, 36, 30)
		end_directions(&frame)
		testing.expect(t, focus.adjustable)
	}
	testing.expect(t, values == [2]int{1, -1})
}
