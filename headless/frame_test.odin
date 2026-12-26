#+test
package headless

import "core:math"
import "core:testing"

// Partition the same shortcut and text commits at every possible
// frame boundary. The field and selection must always end up alike.
@(test)
search_bursts :: proc(t: ^testing.T) {
	for mod in ([2]Key{.Ctrl, .Command}) {
		for cuts in 0..<1<<6 {
			input: Input
			c: Caret
			focus: bool
			buf: [64]u8
			used := copy(buf[:], "previous")
			for i in 0..<7 {
				switch i {
				case 0: commit_text(&input, "earlier")
				case 1: key_event(&input, mod, true)
				case 2: key_event(&input, .F, true)
				case 3: key_event(&input, .F, false)
				case 4: key_event(&input, mod, false)
				case 5: commit_text(&input, "café")
				case 6: commit_text(&input, " 東京")
				}
				if i == 6 || cuts & (1<<uint(i)) != 0 {
					search_keys(&input, buf[:], &used, &focus, &c)
					reset_input(&input)
				}
			}
			if !testing.expect(t, focus && c.at == used && c.mark == used && string(buf[:used]) == "café 東京") do return
		}
	}
}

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

// Compare foreground interaction with the same click, drag and
// keyboard stream sent through two intervening modal layers.
@(test)
layer_routing :: proc(t: ^testing.T) {
	frames: [2]Frame
	defer for &f in frames do destroy_frame(&f)
	input: Input
	for step in 0 ..< 6 {
		reset_input(&input)
		switch step {
		case 0, 1, 4:
			input.keys[0], input.key_count = .Tab, 1
		case 2:
			input.keys[0], input.key_count = .Enter, 1
		case 3:
			input = {
				mouse_pressed   = true,
				mouse_down      = true,
				mouse_inside    = true,
				press_x         = 8,
				press_y         = 4,
				scroll_x        = 2,
				scroll_y        = -4,
				context_pressed = true,
			}
		case 5:
			input.mouse_released, input.mouse_down = true, false
		}
		states: [2][3]Interaction
		for &f, index in frames {
			begin_frame(&f, &input, 700, 400, {})
			if index > 0 {
				shields: [2]Shield
				for &s in shields {
					block_input(&f, &s)
					for item in 1 ..= 3 {
						test := pressable(
							&f,
							0,
							0,
							700,
							400,
							u64(item),
						)
						testing.expect(
							t,
							test == {} && f.input^ == Input{},
						)
					}
				}
				for i := len(shields) - 1; i >= 0; i -= 1 do restore_input(&f, &shields[i])
			}
			for &s, j in states[index] do s = pressable(&f, f32(j) * 50, 0, 50, 30, u64(j + 1))
			testing.expect(
				t,
				len(f.tab_order) == 3 && f.input == &input,
			)
		}
		testing.expect(t, states[0] == states[1])
	}
	f := &frames[0]
	input = {
		mouse_pressed = true,
		mouse_inside = true,
		scroll_x = 2,
		scroll_y = 4,
		context_pressed = true,
		keys = {0 = .Enter},
		key_count = 1,
	}
	s: Shield
	region := Rect{0, 0, 20, 20}
	block_input(f, &s, &region)
	testing.expect(
		t,
		!f.input.mouse_pressed &&
		!f.input.context_pressed &&
		!f.input.mouse_inside &&
		f.input.scroll_y == 0 &&
		f.input.scroll_x == 0 &&
		pressed(f.input, .Enter),
	)
	restore_input(f, &s)
	testing.expect(
		t,
		f.input.mouse_pressed &&
		f.input.context_pressed &&
		f.input.scroll_y != 0,
	)
}

// Compare sparse random access and forward traversal with a materialised
// depth-first walk under every combination of folds and path filters.
@(test)
tree_roundtrip :: proc(t: ^testing.T) {
	Level  :: enum {
		Folder,
		Group,
	}
	bounds :: proc(
		fanout: int,
		level: Level,
		id: int,
	) -> (
		int,
		int,
	) {
		return id * fanout, (id + 1) * fanout
	}
	tree: Tree(Level)
	defer destroy_tree(&tree)
	visible: [3][dynamic]u32
	defer for ids in visible do delete(ids)
	for mask in 0 ..< 64 {
		// Two folders with two groups each.
		for &level, d in tree.open {
			clear(&level)
			for id in 0 ..< (2 << uint(d)) {
				if mask & (1 << uint((id + 2 * d))) != 0 do append(&level, id)
			}
		}
		for filter in 0 ..< 256 {
			for &ids, depth in visible {
				clear(&ids)
				span := 4 >> uint(depth)
				for id in 0 ..< (2 << uint(depth)) {
					if (filter >> uint((id * span))) & ((1 << uint(span)) - 1) != 0 do append(&ids, u32(id))
				}
			}
			index_tree(
				&tree,
				2,
				2,
				bounds,
				filter == 255 ? nil : visible[:],
			)
			cursor := -1
			expected: [14][3]int
			count := 0
			for folder in 0 ..< 2 {
				if (filter >> uint((folder * 4))) & 15 == 0 do continue
				root := count
				expected[count] = {0, folder, -1}
				count += 1
				if mask & (1 << uint(folder)) == 0 do continue
				for group in 2 * folder ..< 2 * folder + 2 {
					if (filter >> uint((group * 2))) & 3 == 0 do continue
					parent := count
					expected[count] = {1, group, root}
					count += 1
					if mask & (1 << uint((group + 2))) == 0 do continue
					for leaf in 2 * group ..< 2 * group + 2 {
						if filter & (1 << uint(leaf)) == 0 do continue
						expected[count] = {2, leaf, parent}
						count += 1
					}
				}
			}
			if !testing.expect(t, tree.count == count) do return
			for e, i in expected[:count] {
				d, id, p := tree_at(&tree, i, &cursor)
				if !testing.expect(t, e == [3]int{d, id, p}) do return
				back := count - 1 - i
				d, id, p = tree_at(&tree, back)
				if !testing.expect(t, expected[back] == [3]int{d, id, p}) do return
			}
		}
	}
}

// A pane's two wheel streams must replay like two isolated lists.
// Transitions through exact fit and one-pixel overflow exercise bars
// that become necessary only after the other gutter has appeared.
@(test)
pane_wheel_replay :: proc(t: ^testing.T) {
	f: Frame
	defer destroy_frame(&f)
	f.reduced_motion = true
	for span in ([?]int{28, 70, 257, 567}) {
		r := Rect{11, 10, f32(span), f32(span + 5)}
		for dw in ([?]int{-SCROLL_W, -1, 0, 1, 71}) {
			for dh in ([?]int{-SCROLL_W, -1, 0, 1, 83}) {
				width, height := int(r.w) + dw, int(r.h) + dh
				pane: Scroll_Pane
				sx, sy: Scroll
				x, y: int
				for step in 0 ..< 24 {
					i := Input {
						mouse_inside  = true,
						mouse_x       = 12,
						mouse_y       = 11,
						direct_scroll = true,
						scroll_y      = f32(3 - step % 5) / 2,
					}
					if step % 3 == 1 do i.shift_down = true
					if step % 3 == 2 do i.scroll_x = f32(4 - step % 6) / 2
					begin_frame(&f, &i, 700, 700, {})
					view, dx, dy, bx, by := scroll_pane(
						&f,
						&pane,
						r,
						width,
						height,
					)
					wide, tall :=
						width >
						int(view.w),
						height >
						int(view.h)
					if !testing.expect(
						t,
						(bx.track > 0) == wide &&
						(by.track > 0) == tall &&
						(view.w < r.w) == tall &&
						(view.h < r.h) == wide &&
						(wide || tall) == (dw > 0 || dh > 0),
					) {
						return
					}
					if wide && i.scroll_x == 0 && (i.shift_down || !tall) do i.scroll_x, i.scroll_y = i.scroll_y, 0
					wheel_y := i.scroll_y
					i.scroll_y = i.scroll_x
					scroll_area(
						&f,
						&sx,
						&x,
						r.x,
						r.y,
						r.h,
						view.w,
						width,
					)
					i.scroll_y = wheel_y
					scroll_area(
						&f,
						&sy,
						&y,
						r.x,
						r.y,
						view.w,
						view.h,
						height,
					)
					if !testing.expect(t, x == dx && y == dy && pane.x == dx && pane.y == dy) do return
				}
			}
		}
	}
}
