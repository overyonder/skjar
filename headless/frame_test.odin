#+test
package headless

import "core:math"
import "core:testing"

// Round-trip the thumb through surface input and integer
// layout. At the end of a long list even a single pixel lost
// in a float conversion can select the previous row.
@(test)
scroll_selection :: proc(t: ^testing.T) {
	frame: Frame
	defer destroy_frame(&frame)
	frame.reduced_motion = true
	stride :: 37
	for count in ([?]int{50, 10_001, 1_000_000}) {
		for percent in ZOOM_STOPS {
			factor := f32(percent) / 100
			frame.zoom = {
				percent = percent,
				scale   = factor,
			}
			scroll: Scroll
			target := 0
			total := count * stride
			input := Input {
				mouse_inside = true,
			}
			for fraction in ([?]f32{0, 0.2, 0.8, 1}) {
				begin_frame(&frame, &input, 800, 600, {})
				w, h := frame.width, math.floor(frame.height)
				// Drag the thumb around its centre.
				_, bar := scroll_area(
					&frame,
					&scroll,
					&target,
					0,
					0,
					w,
					h,
					total,
				)
				input.mouse_down, input.mouse_pressed =
					true, true
				input.press_x = (w - 5) * factor
				input.press_y =
					(9 + bar.position + bar.thumb / 2) * factor
				begin_frame(&frame, &input, 800, 600, {})
				scroll_area(
					&frame,
					&scroll,
					&target,
					0,
					0,
					w,
					h,
					total,
				)
				reset_input(&input)
				input.mouse_y =
					(9 +
						bar.thumb / 2 +
						fraction * (bar.track - bar.thumb)) *
					factor
				if fraction == 1 do input.mouse_y = 600
				if fraction == 0 do input.mouse_y = 0
				input.mouse_down = false
				begin_frame(&frame, &input, 800, 600, {})
				at, _ := scroll_area(
					&frame,
					&scroll,
					&target,
					0,
					0,
					w,
					h,
					total,
				)
				first, end, top := visible_rows(
					at,
					h,
					stride,
					count,
				)
				testing.expect(t, at == target)
				testing.expect(
					t,
					first * stride - int(top) == at,
				)
				testing.expect(t, end * stride >= at + int(h))
				testing.expect(
					t,
					(end - 1) * stride < at + int(h),
				)
				if fraction == 1 {
					testing.expect(
						t,
						end == count && at == total - int(h),
					)
				}

				// The returned range must cover every visible
				// pixel once, including partial rows at both ends.
				for y in 0 ..< int(h) {
					input.mouse_y = (f32(y) + 0.5) * factor
					input.mouse_x = 20
					begin_frame(&frame, &input, 800, 600, {})
					push_clip(&frame, 0, 0, w - 17, h)
					matches := 0
					for row in first ..< end {
						origin :=
							top + f32((row - first) * stride)
						over, _ := hit_rect(
							&frame,
							0,
							origin,
							w,
							stride,
						)
						if over {
							testing.expect(
								t,
								row == (at + y) / stride,
							)
							matches += 1
						}
					}
					pop_clip(&frame)
					if !testing.expect(t, matches == 1) do return
				}
			}
		}
	}
}

// An axis swap must preserve the exact integer offset through
// drag, zoom, a fractional wheel movement and release outside.
@(test)
scroll_axes :: proc(t: ^testing.T) {
	horizontal, vertical: Frame
	defer destroy_frame(&horizontal)
	defer destroy_frame(&vertical)
	horizontal.reduced_motion, vertical.reduced_motion =
		true, true
	for percent in ZOOM_STOPS {
		factor := f32(percent) / 100
		horizontal.zoom = {
			percent = percent,
			scale   = factor,
		}
		vertical.zoom = horizontal.zoom
		a, b: Scroll
		x, y: int
		for i in 0 ..< 70 {
			input := Input {
				mouse_inside   = true,
				press_x        = 794,
				press_y        = 23,
				mouse_down     = i > 0 && i < 50,
				mouse_pressed  = i == 1,
				mouse_released = i == 50,
				mouse_x        = 794,
				mouse_y        = f32(i) * 11,
				release_y      = 630,
				scroll_y       = i > 50 ? -f32(i) / 17 : 0,
				direct_scroll  = true,
			}
			begin_frame(&vertical, &input, 800, 600, {})
			p, py := scroll_area(
				&vertical,
				&a,
				&y,
				0,
				0,
				vertical.width,
				vertical.height,
				37_000_000,
			)
			input.mouse_x, input.mouse_y =
				input.mouse_y, input.mouse_x
			input.press_x, input.press_y =
				input.press_y, input.press_x
			input.release_x, input.release_y =
				input.release_y, input.release_x
			input.scroll_x, input.scroll_y = input.scroll_y, 0
			begin_frame(&horizontal, &input, 600, 800, {})
			q, px := scroll_area(
				&horizontal,
				&b,
				&x,
				0,
				0,
				horizontal.width,
				horizontal.height,
				37_000_000,
				axis = .Horizontal,
			)
			if !testing.expect(t, q == p && x == y && px == py) do return
		}
	}
}
