#+test
package skjar

import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"
import dt "core:time/datetime"
import "gpu"
import "headless"
import "platform"

// Nested entrances may modify only their own range. Replay at fixed
// times across borrowed and owned buffers, including ellipsis rewinds.
@(test)
replay_entrances :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1.25)
	defer delete(pixels)
	win := platform.Window {
		width  = 640,
		height = 480,
		scale  = 150,
	}
	input: headless.Input
	renderer: gpu.Renderer
	contexts: [2]Context
	for &ctx in contexts do init_context(&ctx, &font)
	defer for &ctx in contexts do destroy_context(&ctx)
	storage: [128]gpu.UI_Quad
	start := time.tick_now()
	for frame in 0 ..< 16 {
		reference: []gpu.UI_Quad
		for &ctx, i in contexts {
			begin_frame(&ctx, &win, &input)
			ctx.now = time.tick_add(
				start,
				time.Duration(frame) * 30 * time.Millisecond,
			)
			if i == 1 && frame % 3 != 0 do borrow_quads(&ctx, storage[:])
			push_rect(&ctx, 0, 0, 640, 480, 0x111111)
			page := reveal(&ctx, .Page, u64(frame / 8))
			push_text(&ctx, -3.5, 12, "Skjár", 0xffffff)
			popup := reveal(&ctx, .Popup, u64(frame / 3))
			headless.push_clip(&ctx, 0, 32, 80, 25)
			push_text(
				&ctx,
				0,
				32,
				"ABCDEFGHIJKLMNO",
				0x88ffff,
				80,
			)
			headless.pop_clip(&ctx)
			finish_reveal(&ctx, popup, 0, -5)
			push_rect(&ctx, 35, 80, 20, 20, 0x225588)
			finish_reveal(&ctx, page, 16, 0)
			push_rect(&ctx, 0, 99, 80, 1, 0x555555)
			quads, _ := end_frame(&ctx, &renderer)
			if i == 0 {
				reference = quads
				continue
			}
			if !testing.expect(t, len(quads) == len(reference)) do return
			for q, j in quads do if !testing.expect(t, q == reference[j]) do return
		}
	}
}

// Replay both input orderings across every frame boundary. The layout
// and editor conveniences must emit exactly the direct form's geometry.
@(test)
form_replay :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	for order in 0 ..< 2 {
		for split in 0 ..< 4 {
			views: [2]Context
			for &v in views do init_context(&v, &font)
			defer for &v in views do destroy_context(&v)
			editors: [2]Editor(64)
			clicks, submits: [2]int
			sequence := [3]string{"Ka", "i", "\n"}
			if order == 1 do sequence[1], sequence[2] = sequence[2], sequence[1]
			for step in 0 ..< 5 {
				for &ctx, i in views {
					input: Input
					e := &editors[i]
					switch step {
					case 0:
					case 1:
						input.mouse_inside, input.mouse_pressed =
							true, true
						input.press_x, input.press_y = 40, 35
					case 2, 3:
						start, stop := 0, split
						if step == 3 do start, stop = split, len(sequence)
						for part in sequence[start:stop] {
							if part == "\n" {
								headless.key_event(
									&input,
									.Enter,
									true,
								)
								headless.key_event(
									&input,
									.Enter,
									false,
								)
							} else {
								headless.commit_text(
									&input,
									part,
								)
							}
						}
					case 4:
						input.mouse_inside, input.mouse_pressed =
							true, true
						input.press_x, input.press_y = 40, 90
					}
					{
						context.allocator =
							mem.panic_allocator() if step > 0 else context.allocator
						context.temp_allocator =
							mem.panic_allocator() if step > 0 else context.temp_allocator
						f := frame(&ctx, {420, 260}, &input, {})
						edit: headless.Edit
						saved: bool
						if i == 0 {
							body := column(
								f,
								padding = 24,
								gap = 12,
							)
							edit = field(
								&body,
								e,
								"Name",
								id = 1,
							)
							saved = button(
								&body,
								"Save",
								.Primary,
								id = 2,
							)
						} else {
							edit = field(
								f,
								{24, 24, 372, 36},
								e.buffer[:],
								&e.used,
								&e.focused,
								&e.caret,
								"Name",
								id = 1,
							)
							saved = button(
								f,
								24,
								72,
								372,
								36,
								"Save",
								true,
								id = 2,
							)
						}
						if saved do clicks[i] += 1
						if edit.submitted {
							submits[i] += 1
							assert(!pressed(f, .Enter))
						}
					}
				}
				a, b := &views[0], &views[1]
				if !testing.expect(t, editors[0] == editors[1] && a.focus == b.focus && a.activated == b.activated) do return
				if !testing.expect(t, len(a.quads) == len(b.quads) && len(a.clips) == len(b.clips)) do return
				for q, n in a.quads do if !testing.expect(t, q == b.quads[n]) do return
				for r, n in a.clips do if !testing.expect(t, r == b.clips[n]) do return
			}
			testing.expect(
				t,
				submits == [2]int{1, 1} &&
				clicks == [2]int{1, 1},
			)
			testing.expect(
				t,
				value(&editors[0]) ==
				("Kai" if order == 0 else "Ka"),
			)
		}
	}
}

// Window systems can deliver the same typing in a single wake, in
// several bursts, or one event per draw. Every field must agree.
@(test)
tabbed_edits :: proc(t: ^testing.T) {
	events :: 90
	reference: [3]Editor(192)
	submitted: [3]int
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	for batch in 1 ..= events {
		view: Context
		init_context(&view, &font)
		defer destroy_context(&view)
		buffer: headless.Input_Buffer
		defer headless.destroy_input_buffer(&buffer)
		input := Input {
			buffer = &buffer,
		}
		editors: [3]Editor(192)
		submits: [3]int
		for first := -batch; first < events; first += batch {
			headless.reset_input(&input)
			for n in first ..< min(first + batch, events) {
				if n < 0 do continue
				if n % 3 == 1 {
					headless.commit_text(
						&input,
						n % 2 == 0 ? "Ægir" : "Skjár",
					)
				} else {
					input.shift_down = n % 5 == 0
					key: Key =
						n == events - 1 ? .Enter : n % 3 == 0 ? .Tab : n % 4 == 1 ? .Escape : .Left
					headless.key_event(&input, key, true)
					headless.key_event(&input, key, false)
				}
			}
			if first >= 0 {
				context.allocator = mem.panic_allocator()
				context.temp_allocator = mem.panic_allocator()
			}
			f := frame(&view, {480, 320}, &input, {})
			body := column(f, padding = 12, gap = 4)
			for &e, i in editors {
				result := field(
					&body,
					&e,
					"Name",
					id = u64(i + 1),
				)
				if result.submitted do submits[i] += 1
			}
		}
		if batch == 1 {
			reference, submitted = editors, submits
			testing.expect(
				t,
				submits[0] + submits[1] + submits[2] == 1,
			)
			for e in editors do testing.expect(t, e.used != 0)
		}
		if !testing.expect(t, submits == submitted && view.focus == 0) do return
		for &e, i in editors {
			r := reference[i]
			if !testing.expect(t, value(&e) == value(&r) && e.caret.at == r.caret.at && e.caret.mark == r.caret.mark && !e.focused) do return
		}
	}
}

// Applications that bake all of their own faces can omit the default
// font. An icon-only strip must emit the same geometry with either atlas.
@(test)
icon_atlas_independence :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	icons: [len(Icon)]Icon
	for mark in Icon do icons[int(mark)] = mark
	win := platform.Window {
		width  = 1280,
		height = 240,
		scale  = 120,
	}
	renderer: gpu.Renderer
	contexts: [2]Context
	init_context(&contexts[0], &font)
	init_context(&contexts[1], nil)
	defer for &ctx in contexts do destroy_context(&ctx)
	for index in 0 ..< len(icons) {
		reference: []gpu.UI_Quad
		for &ctx, i in contexts {
			ctx.reduced_motion = true
			input := headless.Input {
				mouse_inside = true,
				mouse_x      = f32(index * 45 + 20),
				mouse_y      = 15,
			}
			begin_frame(&ctx, &win, &input)
			for style, at in ([?]Group{.Segments, .Navigation, .Tabs, .Toolbar}) {
				button_group(
					&ctx,
					{0, f32(46 * at), 1200, 38},
					nil,
					index,
					style,
					icons = icons[:],
				)
			}
			quads, _ := end_frame(&ctx, &renderer)
			if i == 0 {
				reference = quads
				continue
			}
			if !testing.expect(t, len(quads) == len(reference) && len(quads) > 0) do return
			for q, j in quads do if !testing.expect(t, q == reference[j]) do return
		}
	}
}

// Resizing and interleaving paragraphs must leave earlier breaks intact.
// Replay the entire composition without either allocator once warmed.
@(test)
paragraph_replay :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)
	win := platform.Window {
		width  = 640,
		height = 480,
		scale  = 120,
	}
	input: headless.Input
	baseline: [dynamic]gpu.UI_Quad
	defer delete(baseline)
	view: Inspector
	defer destroy_inspector(&view)
	for pass in 0 ..< 2 {
		{
			context.allocator =
				pass == 1 ? mem.panic_allocator() : context.allocator
			context.temp_allocator =
				pass == 1 ? mem.panic_allocator() : context.temp_allocator
			begin_frame(&ctx, &win, &input)
			for width in 12 ..< 220 {
				row := headless.strip(
					{0, 0, f32(width), 64},
					.Horizontal,
					2,
					gap = 4,
					weight = 3,
				)
				a := headless.take(&row, 2)
				b := headless.take(&row)
				label := wrap(
					&ctx,
					"Skjár  •  Ægir\nWindows and Linux",
					a.w,
				)
				value := wrap(&ctx, "123456789", b.w)
				if prepare_inspector(&view, 1, f32(width), 80) {
					property(
						&ctx,
						&view,
						"Platform",
						"Windows\nLinux",
					)
					property(
						&ctx,
						&view,
						"Platform",
						"Skjár  •  Ægir",
					)
					property(
						&ctx,
						&view,
						"A very long title",
						"A very long value",
					)
				}
				headless.push_clip(&ctx, 10, 15, 180, 42)
				inspector(&ctx, &view, 10, -f32(width))
				headless.pop_clip(&ctx)
				y := f32(16)
				paragraph(
					&ctx,
					a.x,
					&y,
					label,
					0xffffff,
					limit = 2,
				)
				paragraph(
					&ctx,
					b.x,
					&y,
					value,
					0xffffff,
					limit = 1,
				)
			}
		}
		if pass == 0 do append(&baseline, ..ctx.quads[:])
		if !testing.expect(t, len(ctx.quads) == len(baseline) && len(baseline) > 0) do return
		for q, i in ctx.quads do if !testing.expect(t, q == baseline[i]) do return
	}
}

// Resolve every imported scheme through the public selection
// path and check the least contrasting pair on each surface.
@(test)
preset_contrast :: proc(t: ^testing.T) {
	theme: Theme
	for &s in TINTED {
		if !testing.expect(
			t,
			scheme_for(s.key, s.light) == &s,
		) {
			return
		}
		if !testing.expect(
			t,
			use_preset(&theme, s.key, s.light),
		) {
			return
		}
		set_palette(&theme, !s.light)
		testing.expect(t, theme.light == s.light)
		testing.expect(
			t,
			current_choice(&theme).preset == s.key,
		)
		p := &theme.palette
		inks :: bit_set[Tag] {
			.Text,
			.Muted,
			.Secondary,
			.Accent,
			.Confirmed,
			.Override,
			.Excluded,
		}
		for bg in SURFACES {
			for fg in inks {
				if contrast(p[fg], p[bg]) < 4.5 {
					testing.expect(
						t,
						false,
						fmt.tprint(s.key, fg, bg),
					)
				}
			}
		}
		if contrast(p[.On_Accent], p[.Accent]) < 4.5 {
			testing.expect(t, false, s.key)
		}
	}
}

// Replay the same input against a custom control and stock
// widgets. Alternate two windows to catch shared palette,
// keyboard, clipping and pointer state.
@(test)
independent_frames :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1.25)
	defer delete(pixels)
	win := platform.Window {
		width  = 400,
		height = 300,
		scale  = 150,
	}
	contexts: [2]Context
	for &ctx, i in contexts {
		init_context(&ctx, &font)
		ctx.reduced_motion = true
		ctx.theme.preferences.mode = i == 0 ? .Light : .Dark
		ctx.zoom = {
			percent = 125,
			scale   = 1.25,
		}
	}
	defer for &ctx in contexts do destroy_context(&ctx)

	plain: headless.Frame
	defer headless.destroy_frame(&plain)
	plain.zoom = contexts[0].zoom
	baseline: [dynamic]gpu.UI_Quad
	defer delete(baseline)
	events := [?]headless.Input {
		{},
		{key_count = 2, keys = {0 = .Tab, 1 = .Enter}},
		{key_count = 2, keys = {0 = .Tab, 1 = .Space}},
		{mouse_pressed = true, press_x = 20, press_y = 65},
		{mouse_pressed = true, press_x = 25, press_y = 25},
		{
			key_count = 2,
			keys = {0 = .Tab, 1 = .Space},
			shift_down = true,
		},
		{},
	}
	for event, index in events {
		input := event
		headless.begin_frame(&plain, &input, 400, 300, {})
		headless.push_clip(&plain, 0, 0, 175, 100)
		headless.push_clip(&plain, 18, 0, 180, 120)
		a := headless.pressable(&plain, 10, 10, 90, 30, 1)
		b := headless.pressable(&plain, 12, 47, 24, 24, 2)
		for &ctx, i in contexts {
			snapshot := i == 0 ? event : headless.Input{}
			begin_frame(&ctx, &win, &snapshot)
			headless.push_clip(&ctx, 0, 0, 175, 100)
			headless.push_clip(&ctx, 18, 0, 180, 120)
			first := button(
				&ctx,
				10,
				10,
				90,
				30,
				"Skjár",
				id = 1,
			)
			second := checkbox(&ctx, 15, 50, 18, true, id = 2)
			headless.pop_clip(&ctx)
			headless.pop_clip(&ctx)
			if i == 0 {
				testing.expect(t, first == a.pressed)
				testing.expect(t, second == b.pressed)
				testing.expect(t, ctx.focus == plain.focus)
				continue
			}
			testing.expect(
				t,
				!first && !second && ctx.focus == 0,
			)
			if index == 0 do append(&baseline, ..ctx.quads[:])
			testing.expect(t, len(baseline) == len(ctx.quads))
			for q, j in ctx.quads {
				testing.expect(t, q == baseline[j])
				testing.expect(
					t,
					ctx.clips[q.clip_index] == plain.clips[2],
				)
			}
		}
		headless.pop_clip(&plain)
		headless.pop_clip(&plain)
		testing.expect(
			t,
			contexts[0].quads[0] != contexts[1].quads[0],
		)
	}
}

// Incrementally editing a document must give the same line
// offsets as opening the result afresh, including when a full
// buffer rejects a replacement or a selection spans newlines.
@(test)
text_index_roundtrip :: proc(t: ^testing.T) {
	area, reference: Text_Area
	defer destroy_text_area(&area)
	defer destroy_text_area(&reference)
	buf: [4096]u8
	used := 0
	index_text(&area, "")
	c := &area.caret
	for &scheme, i in TINTED {
		line := i % len(area.starts)
		start := area.starts[line]
		if i % 7 == 0 {
			headless.set_caret(c, start)
			headless.set_caret(
				c,
				line_end(
					&area,
					min(line + 1, len(area.starts) - 1),
				),
				true,
			)
		} else if i % 5 == 0 {
			headless.set_caret(c, line_end(&area, line))
		} else do headless.set_caret(c, start)
		input := headless.Input{}
		input.text_len = u8(
			copy(
				input.text_buf[:],
				i % 4 == 0 ? "Skjár\nÆgir\n" : scheme.name,
			),
		)
		if i % 3 == 0 do input.keys[0], input.key_count = .Enter, 1
		if i % 5 == 0 do input.keys[0], input.key_count = .Backspace, 1
		headless.edit_input(
			&input,
			buf[:],
			&used,
			c,
			.Multiline,
			&area.starts,
		)
		index_text(&reference, string(buf[:used]))
		if !testing.expect(t, len(area.starts) == len(reference.starts)) do return
		for at, j in area.starts do if !testing.expect(t, at == reference.starts[j]) do return
	}
}

// An equal-length password produces the same visible geometry
// for every input, including selection and caret placement.
@(test)
masked_atlas :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)
	win := platform.Window {
		width  = 640,
		height = 480,
		scale  = 120,
	}
	input: headless.Input
	sample: [dynamic]gpu.UI_Quad
	defer delete(sample)
	for value, i in ([?]string{"abcdef", "Skjár!", "Æ ø Ð!", "123456"}) {
		begin_frame(&ctx, &win, &input)
		c: headless.Caret
		headless.set_caret(&c, 0)
		headless.set_caret(&c, len(value), true)
		entry(
			&ctx,
			{10, 10, 160, 42},
			value,
			true,
			&c,
			kind = .Password,
		)
		if i == 0 do append(&sample, ..ctx.quads[:])
		if !testing.expect(t, len(ctx.quads) == len(sample) && len(sample) > 6) do return
		for q, j in ctx.quads do if !testing.expect(t, q == sample[j]) do return
	}
}

// The same leaf should be reachable through keyboard and pointer
// after opening at any edge, including overlapping menu surfaces.
@(test)
menu_replay :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)
	win := platform.Window {
		width  = 480,
		height = 360,
		scale  = 120,
	}
	children := [?]Menu_Item {
		{title = "Unavailable", disabled = true},
		{title = "Reset", id = 7},
	}
	items := [?]Menu_Item {
		{title = "Ignored", id = 3},
		{title = "Options", children = children[:]},
	}
	for w in ([?]u32{280, 480, 940}) {
		win.width = w
		for left in ([?]bool{false, true}) {
			for keys in ([?]bool{false, true}) {
				s: Menu
				input := headless.Input {
					context_pressed = true,
					context_x       = left ? 1 : f32(w - 1),
					context_y       = left ? 1 : 359,
				}
				for step in 0 ..< 3 {
					if step > 0 {
						input = {}
						if keys {
							if step == 1 do input.keys[0], input.keys[1], input.key_count = .End, .Right, 2
							else do input.keys[0], input.key_count = .Enter, 1
						} else {
							p := s.bounds[step - 1]
							input.mouse_inside, input.mouse_pressed =
								true, true
							input.press_x, input.press_y =
								p.x + 40, p.y + 56
							input.mouse_x, input.mouse_y =
								input.press_x, input.press_y
						}
					}
					begin_frame(&ctx, &win, &input)
					id, picked := context_menu(
						&ctx,
						&s,
						{0, 0, ctx.width, ctx.height},
						items[:],
					)
					if !testing.expect(t, len(ctx.clip_stack) == 0 && ctx.input == &input) do return
					if step < 2 {
						if !testing.expect(t, !picked && s.depth == step + 1) do return
					} else if !testing.expect(t, picked && id == 7 && s.depth == 0) do return
				}
			}
		}
	}
}

// Drive the command palette and autocomplete through the same
// filter, including a change to a label without changing its size.
@(test)
picker_replay :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)
	win := platform.Window {
		width  = 800,
		height = 640,
		scale  = 120,
	}
	values: [len(TINTED)]string
	commands: [len(TINTED)]struct {
		title, detail: string,
	}
	for &v, i in values {
		v = TINTED[i].name
		commands[i].title = v
		commands[i].detail = TINTED[i].key
	}
	states: [2]headless.Picker
	defer for &p in states do headless.destroy_picker(&p)
	for &p, mode in states {
		for pass in 0 ..< 2 {
			storage: [192]u8
			p.open = true
			input: headless.Input
			used := copy(
				storage[:],
				mode == 0 ? values[0] : commands[0].detail,
			)
			for step in 0 ..< 2 {
				begin_frame(&ctx, &win, &input)
				if step == 1 do input.keys[0], input.key_count = .Enter, 1
				picked := -1
				{
					no_heap := mem.panic_allocator()
					context.allocator =
						pass == 1 ? no_heap : context.allocator
					context.temp_allocator =
						pass == 1 ? no_heap : context.temp_allocator
					if mode == 0 {
						picked, _ = combo_box(
							&ctx,
							{20, 32, 380, 36},
							&p,
							values[:],
							storage[:],
							&used,
						)
					} else {
						picked = command_palette(
							&ctx,
							&p,
							commands[:],
							storage[:],
							&used,
						)
					}
				}
				if !testing.expect(t, step == 0 ? p.open && picked == -1 : !p.open && picked == 0) do return
			}
		}
	}
	commands[0].title, commands[0].detail =
		commands[1].title, commands[1].detail
	headless.filter_choices(
		&states[1],
		commands[:],
		TINTED[0].key,
		1,
	)
	for i in states[1].indices do testing.expect(t, i != 0)
}

// The same cell must survive hiding columns, resizing and scrolling.
// Edits borrow one draft regardless of the number of records.
@(test)
table_replay :: proc(t: ^testing.T) {
	Col :: enum {
		Name,
		Hidden,
		Value,
	}
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)
	ctx.reduced_motion = true
	win := platform.Window {
		width  = 680,
		height = 480,
		scale  = 120,
	}
	titles := [Col]string {
		.Name   = "Key",
		.Hidden = "Note",
		.Value  = "Value",
	}
	data := make([][Col]string, 10000)
	defer delete(data)
	for &item in data do item = titles
	for pass in 0 ..< 2 {
		draft: [32]u8
		edit := headless.Cell_Editor {
			draft = draft[:],
		}
		list := headless.List {
			scroll = 9997 * 32,
		}
		drag: headless.Column_Drag
		offsets := [2]i16{11, 19}
		order := Sort {
			column = -1,
		}
		start: int
		for step in 0 ..< 9 {
			input: headless.Input
			switch step {
			case 0:
				input.mouse_pressed, input.press_x, input.press_y =
					true, 30, 78
			case 1:
				input.keys[0], input.key_count = .Enter, 1
			case 2:
				input.text_len = u8(
					copy(input.text_buf[:], "Skjár"),
				)
			case 3:
				input.keys[0], input.key_count = .Tab, 1
			case 4:
				input.keys[0], input.key_count = .Enter, 1
			case 5:
				input.text_len = u8(
					copy(input.text_buf[:], "new"),
				)
			case 6:
				input.keys[0], input.key_count = .Escape, 1
			case 7, 8:
				input.mouse_pressed, input.press_x, input.press_y =
					true, 400, 15
			}
			change: headless.Cell_Edit
			sorted: bool
			edge: f32
			{
				if pass == 1 {
					context.allocator = mem.panic_allocator()
					context.temp_allocator =
						mem.panic_allocator()
				}
				begin_frame(&ctx, &win, &input)
				cols, _, _ := columns(
					&ctx,
					&drag,
					offsets[:],
					0,
					0,
					600,
					bit_set[Col]{.Name, .Value},
					&start,
					{.Name = 100, .Hidden = 1, .Value = 100},
					{.Name = 1, .Hidden = 1, .Value = 1},
					{.Name = 70, .Hidden = 1, .Value = 70},
					0,
					right_offsets = true,
				)
				edge = cols.x[.Value]
				change, sorted = table(
					&ctx,
					{0, 0, 617, 136},
					&list,
					&cols,
					data,
					&titles,
					&order,
					&edit,
				)
			}
			if !testing.expect(t, edge == 319 && len(ctx.clip_stack) == 0 && len(ctx.quads) < 160 && list.selected == 9998) do return
			if !testing.expect(t, change.changed == (step == 3) && sorted == (step >= 7)) do return
			if step == 3 && !testing.expect(t, change.row == 9998 && change.column == int(Col.Name) && change.value == "Skjár" && edit.column == int(Col.Value)) do return
			if step >= 7 && !testing.expect(t, order.column == int(Col.Value) && order.descending == (step == 8)) do return
		}
	}
}

// Replay the picker across leap day and midnight. A cancelled month
// change must leave the committed date alone.
@(test)
calendar_replay :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)
	win := platform.Window {
		width  = 800,
		height = 600,
		scale  = 120,
	}
	for pass in 0 ..< 2 {
		cal: headless.Calendar
		date := dt.Date{2024, 1, 31}
		clock := dt.Time {
			hour   = 23,
			minute = 59,
		}
		for step in 0 ..< 7 {
			inp: headless.Input
			switch step {
			case 0, 4:
				inp.mouse_pressed, inp.press_x, inp.press_y =
					true, 40, 21
			case 1, 5:
				inp.key_count, inp.keys[0] = 1, .Page_Down
			case 2:
				inp.key_count, inp.keys[0] = 1, .Enter
			case 3:
				inp.mouse_pressed, inp.press_x, inp.press_y =
					true, 515, 21
			case 6:
				inp.key_count, inp.keys[0] = 1, .Escape
			}
			changed: bool
			{
				if pass == 1 {
					context.allocator = mem.panic_allocator()
					context.temp_allocator =
						mem.panic_allocator()
				}
				begin_frame(&ctx, &win, &inp)
				time_picker(&ctx, {400, 10, 260, 32}, &clock)
				changed = date_picker(
					&ctx,
					{20, 10, 240, 32},
					&cal,
					&date,
				)
			}
			if !testing.expect(t, changed == (step == 2)) do return
		}
		if !testing.expect(t, !cal.open && date == dt.Date{2024, 2, 29} && clock.hour == 0 && clock.minute == 59) do return
	}
}

// Feed the painted quads back as physical pointer events. Hold each
// thumb through a resize, then release well outside the pane.
@(test)
scroll_pane_roundtrip :: proc(t: ^testing.T) {
	ctx: Context
	init_context(&ctx, nil)
	defer destroy_context(&ctx)
	ctx.reduced_motion = true
	win := platform.Window {
		width  = 1100,
		height = 830,
		scale  = 120,
	}
	for percent in headless.ZOOM_STOPS {
		z := f32(percent) / 100
		ctx.zoom = {
			percent = percent,
			scale   = z,
		}
		for axis in 0 ..< 2 {
			pane: headless.Scroll_Pane
			r := headless.Rect{17, 31, 448, 350}
			input := headless.Input {
				mouse_inside = true,
			}
			sizes := [2]int{37_000_009, 48_000_011}
			offsets: [2]int
			thumb: [4]f32
			for step in 0 ..< 6 {
				headless.reset_input(&input)
				switch step {
				case 0:
				case 1, 2:
					// First try the unused corner, then the thumb.
					x, y := r.x + r.w - 3, r.y + r.h - 3
					if step == 2 {
						x, y =
							thumb.x +
							thumb.z / 2,
							thumb.y +
							thumb.w / 2
					}
					input.mouse_x, input.mouse_y = x * z, y * z
					input.press_x, input.press_y = x * z, y * z
					input.mouse_pressed, input.mouse_down =
						true, true
				case 3:
					r.w, r.h = 311, 217
					sizes[axis] = 640
					input.mouse_x, input.mouse_y =
						(r.x + 144) * z, (r.y + 103) * z
				case 4:
					input.mouse_inside, input.mouse_down =
						false, false
					input.mouse_released = true
					input.release_x, input.release_y = 1300, 920
				case 5:
					r.w, r.h = 431, 366
					sizes[axis] = 28
				}
				view: headless.Rect
				{
					context.allocator = mem.panic_allocator()
					context.temp_allocator =
						mem.panic_allocator()
					begin_frame(&ctx, &win, &input)
					view, offsets[0], offsets[1] = scroll_pane(
						&ctx,
						&pane,
						r,
						sizes[0],
						sizes[1],
					)
				}
				if !testing.expect(t, len(ctx.quads) == (step == 5 ? 2 : 4)) do return
				if !testing.expect(t, offsets[1 - axis] == 0 && offsets == [2]int{pane.x, pane.y}) do return
				active := step == 2 || step == 3
				if !testing.expect(t, pane.horizontal.dragging == (active && axis == 0) && pane.vertical.dragging == (active && axis == 1)) do return
				if step == 5 {
					if !testing.expect(t, offsets[axis] == 0 && (axis == 0 ? view.h == r.h : view.w == r.w)) do return
					continue
				}
				track := ctx.quads[2 * axis].rect
				thumb = ctx.quads[2 * axis + 1].rect
				run := track[axis + 2] - thumb[axis + 2]
				limit :=
					sizes[axis] -
					int(axis == 0 ? view.w : view.h)
				if !testing.expect(t, run > 0 && abs(thumb[axis] - track[axis] - f32(offsets[axis]) * run / f32(limit)) < 0.001) do return
				if step < 3 do testing.expect(t, offsets[axis] == 0)
				if step == 3 {
					pointer :=
						axis == 0 ? ctx.input.mouse_x : ctx.input.mouse_y
					testing.expect(
						t,
						abs(
							thumb[axis] +
							thumb[axis + 2] / 2 -
							pointer,
						) <
						1,
					)
				}
				if step == 4 do testing.expect(t, offsets[axis] == limit)
			}
		}
	}
}

// Feed the viewer's two rendered thumbs back in as input, then reopen
// the spread from the saved centre offsets. Check the actual image quads.
@(test)
viewer_pan_roundtrip :: proc(t: ^testing.T) {
	ctx: Context
	init_context(&ctx, nil)
	defer destroy_context(&ctx)
	win := platform.Window{width = 960, height = 720, scale = 120}
	r := headless.Rect{21, 35, 560, 388}
	pages := [2]Page_Image{
		{image = {w = 768, h = 1024}, opacity = 255},
		{image = {w = 1400, h = 1040}, opacity = 255},
	}
	for count in 0 ..= 2 {
		for rotation in 0 ..< 4 {
			g := headless.Pan{zoom = 6}
			variant := max(1, 2 * count)
			input: headless.Input
			last: [4]f32
			for zoom in ([?]f32{1, 1.25, 1.5625, 2.3, 4.8, 6}) {
				g.zoom = zoom
				begin_frame(&ctx, &win, &input)
				image_viewer(&ctx, r, &g, pages[0].image, rotation)
				if !testing.expect(t, g.dx == 0 && g.dy == 0) do return
			}
			for step in 0 ..< 7 {
				input = {mouse_inside = true}
				if step > 0 && step < 5 {
					axis := (step - 1) / 2
					thumb := ctx.quads[axis * 2 + 1].rect
					x, y := thumb.x + thumb.z / 2, thumb.y + thumb.w / 2
					if step % 2 == 1 {
						input.press_x, input.press_y = x, y
						input.mouse_pressed, input.mouse_down = true, true
					} else {
						if axis == 0 do x = 955
						else do y = 715
						input.release_x, input.release_y = x, y
						input.mouse_released = true
					}
					input.mouse_x, input.mouse_y = x, y
				}
				if step == 5 {
					g = {zoom = g.zoom, dx = g.dx, dy = g.dy}
					if count > 0 {
						preview := pages
						preview[count - 1] = {}
						begin_frame(&ctx, &win, &input)
						page_spread(&ctx, r, nil, preview[:count], rotation, true)
						if !testing.expect(t, len(ctx.quads) == variant - 2) do return
					}
				}
				if step == 6 do g.zoom = 1
				begin_frame(&ctx, &win, &input)
				if count == 0 {
					image_viewer(&ctx, r, &g, pages[0].image, rotation)
				} else {
					page_spread(&ctx, r, &g, pages[:count], rotation)
				}
				if !testing.expect(t, !g.panning) do return
				if step == 6 {
					if !testing.expect(t, len(ctx.quads) == variant && g.pane == {}) do return
					continue
				}
				if !testing.expect(t, len(ctx.quads) == 4 + variant) do return
				q := ctx.quads[len(ctx.quads) - 1]
				view := ctx.clips[q.clip_index]
				if !testing.expect(t, view.w == r.w - SCROLL_W && view.h == r.h - SCROLL_W) do return
				if step >= 2 do testing.expect(t, abs(q.rect.x + q.rect.z - view.x - view.w) < 1)
				if step >= 4 do testing.expect(t, abs(q.rect.y + q.rect.w - view.y - view.h) < 1)
				if step == 5 do testing.expect(t, q.rect == last)
				last = q.rect
			}
		}
	}
}

// Recover the same column after dragging its divider, panning all the
// way across the table and returning. Vertical motion belongs to the rows.
@(test)
scrolling_columns_roundtrip :: proc(t: ^testing.T) {
	Col :: enum {Title, Year, System, Notes}
	ctx: Context
	init_context(&ctx, nil)
	defer destroy_context(&ctx)
	ctx.reduced_motion = true
	win := platform.Window{width = 1280, height = 960, scale = 120}
	for percent in headless.ZOOM_STOPS {
		z := f32(percent) / 100
		ctx.zoom = {percent = percent, scale = z}
		start: int
		drag: headless.Column_Drag
		offsets: [len(Col)]i16
		x: headless.Scroll
		list: headless.List
		cols, saved: headless.Columns(Col)
		press: f32
		for step in 0 ..< 7 {
			input := headless.Input{mouse_inside = true, mouse_x = 245*z, mouse_y = 140*z}
			switch step {
			case 0:
			case 1:
				input.mouse_x = 56 * z
				input.scroll_x, input.scroll_y = 17, 9
			case 2:
				press = (cols.x[.System] - 8) * z
				input.mouse_pressed, input.mouse_down = true, true
				input.press_x, input.mouse_x = press, press
				input.press_y, input.mouse_y = 20*z, 20*z
			case 3:
				input.mouse_released, input.release_x = true, press + 19*z
				input.release_y = 20*z
			case 4:
				saved = cols
				input.mouse_x = 56 * z
				input.shift_down, input.scroll_y = true, 200
			case 5:
				input.scroll_x = -200
			case 6:
				input.scroll_x = 17
			}
			begin_frame(&ctx, &win, &input)
			cols, _, _ = columns(
				&ctx, &drag, offsets[:], 0, 0, 416, ~bit_set[Col]{}, &start,
				{.Title = 142, .Year = 114, .System = 177, .Notes = 155}, {},
				{.Title = 85, .Year = 65, .System = 86, .Notes = 78}, 0,
				horizontal = &x, height = 380,
			)
			scroll_rows(&ctx, &list.motion, &list.scroll, 0, 40, 433, 323, 32, 200)
			if !testing.expect(t, drag.active == (step == 2) && len(ctx.clip_stack) == 0) do return
			if !testing.expect(t, list.scroll == (step == 0 ? 0 : 27)) do return
			if !testing.expect(t, cols.x[.Title] == 0 && cols.width[.Title] == 142) do return
			if step == 4 do testing.expect(t, cols.x[.Notes] + cols.width[.Notes] == 416)
			if step == 6 do testing.expect(t, cols == saved && offsets[1] == 19)
		}
	}
}


// Retained caches must replay identical geometry when bounds, clip,
// scale and theme match, invalidate when any of them change, and
// spill cleanly from a mapped buffer without leaking.
@(test)
cache_roundtrip_and_spill :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	win := platform.Window{width = 400, height = 300, scale = 120}
	input: headless.Input
	renderer: gpu.Renderer
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)

	cache: Cache
	defer destroy_cache(&cache)
	area_pts := [3][2]f32{{10, 40}, {30, 20}, {50, 35}}
	img := picture_rect(0, 0, 24, 24)
	draw_body :: proc(ctx: ^Context, pts: [][2]f32, img: Glyph) {
		push_rect(ctx, 10, 10, 40, 20, ctx.theme.palette[.Accent], 4)
		push_outline(ctx, 10, 10, 40, 20, 2, 0xffffff, 4)
		push_image(ctx, img, 60, 10, 24, 24, radius = 12)
		area(ctx, pts, 50, 0x3b82f6)
		polyline(ctx, pts, 0x3b82f6, 1.5)
	}

	// Frame 1: record into cache under clip 1.
	begin_frame(&ctx, &win, &input)
	headless.push_clip(&ctx.frame, 0, 0, 200, 150)
	recorded := begin_cache(&ctx, &cache, {0, 0, 200, 150})
	if recorded {
		draw_body(&ctx, area_pts[:], img)
		end_cache(&ctx, &cache)
	}
	headless.pop_clip(&ctx.frame)
	q1, _ := end_frame(&ctx, &renderer)
	saved := make([]gpu.UI_Quad, len(q1))
	defer delete(saved)
	copy(saved, q1)
	testing.expect(t, recorded && len(saved) == 7)
	testing.expect(t, saved[1].color == gpu.pack_hex(0xffffff, 0))
	testing.expect(t, saved[2].corner_radius == 12)

	// Frame 2: identical state hits cache and replays bit-for-bit.
	begin_frame(&ctx, &win, &input)
	headless.push_clip(&ctx.frame, 0, 0, 200, 150)
	recorded = begin_cache(&ctx, &cache, {0, 0, 200, 150})
	if recorded do end_cache(&ctx, &cache)
	headless.pop_clip(&ctx.frame)
	q2, _ := end_frame(&ctx, &renderer)
	testing.expect(t, !recorded && len(q2) == len(saved))
	if len(q2) == len(saved) {
		for i in 0 ..< len(saved) do testing.expect(t, q2[i] == saved[i])
	}

	// Frame 3: same clip index (1) with different clip bounds must invalidate.
	begin_frame(&ctx, &win, &input)
	headless.push_clip(&ctx.frame, 0, 0, 180, 150)
	recorded = begin_cache(&ctx, &cache, {0, 0, 200, 150})
	if recorded {
		draw_body(&ctx, area_pts[:], img)
		end_cache(&ctx, &cache)
	}
	headless.pop_clip(&ctx.frame)
	_, _ = end_frame(&ctx, &renderer)
	testing.expect(t, recorded)

	// Frame 4: theme change must invalidate cached palette colours.
	use_preset(&ctx.theme, "base16/nord", false)
	begin_frame(&ctx, &win, &input)
	headless.push_clip(&ctx.frame, 0, 0, 180, 150)
	recorded = begin_cache(&ctx, &cache, {0, 0, 200, 150})
	if recorded {
		draw_body(&ctx, area_pts[:], img)
		end_cache(&ctx, &cache)
	}
	headless.pop_clip(&ctx.frame)
	q4, _ := end_frame(&ctx, &renderer)
	testing.expect(t, recorded && q4[0].color != saved[0].color)

	// Frame 5: mapped buffer spill on cache replay preserves prefix + cache.
	tiny: [4]gpu.UI_Quad
	begin_frame(&ctx, &win, &input)
	borrow_quads(&ctx, tiny[:])
	push_rect(&ctx, 0, 0, 10, 10, 0x112233)
	headless.push_clip(&ctx.frame, 0, 0, 180, 150)
	recorded = begin_cache(&ctx, &cache, {0, 0, 200, 150})
	if recorded do end_cache(&ctx, &cache)
	headless.pop_clip(&ctx.frame)
	q5, _ := end_frame(&ctx, &renderer)
	testing.expect(t, !recorded && len(q5) == 1 + len(saved))
	testing.expect(t, q5[0].color == gpu.pack_hex(0x112233))
	testing.expect(t, q5[1] == q4[0])
}

// Nested rotations compose on both owned and mapped buffers, including
// already-rotated strokes.
@(test)
rotation_composition_and_mapped_staging :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	win := platform.Window{width = 400, height = 300, scale = 120}
	input: headless.Input
	renderer: gpu.Renderer
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)

	mapped: [32]gpu.UI_Quad
	begin_frame(&ctx, &win, &input)
	borrow_quads(&ctx, mapped[:])
	push_rect(&ctx, 0, 0, 10, 10, 0x223344)
	outer := begin_rotation(&ctx, 100, 100, 30)
	inner := begin_rotation(&ctx, 100, 100, 60)
	push_rect(&ctx, 110, 95, 20, 10, 0xff0000) // center (120, 100) -> +90deg -> (100, 120)
	stroke(&ctx, 100, 100, 120, 100, 0x00ff00, 2)
	end_rotation(&ctx, inner)
	end_rotation(&ctx, outer)
	quads, _ := end_frame(&ctx, &renderer)
	testing.expect(t, len(quads) == 3)
	if len(quads) == 3 {
		// Prefix quad stayed unrotated.
		testing.expect(t, (quads[0].flags & gpu.QUAD_FLAG_ROTATE) == 0)
		// Rotated rect center moved from (120,100) to (100,120) with axis ~(0,1).
		rc := [2]f32{quads[1].rect.x + quads[1].rect.z * 0.5, quads[1].rect.y + quads[1].rect.w * 0.5}
		testing.expect(t, abs(rc.x - 100) < 1e-3 && abs(rc.y - 120) < 1e-3)
		testing.expect(t, abs(quads[1].axis.x) < 1e-3 && abs(quads[1].axis.y - 1) < 1e-3)
		// Horizontal stroke rotated 90 deg becomes vertical axis ~(0,1).
		testing.expect(t, (quads[2].flags & gpu.QUAD_FLAG_STROKE) == gpu.QUAD_FLAG_STROKE)
		testing.expect(t, abs(quads[2].axis.x) < 1e-3 && abs(quads[2].axis.y - 1) < 1e-3)
	}
}

// Moving across interactive widgets must set their cursor and always
// return to the default arrow on empty canvas.
@(test)
cursor_widget_transitions :: proc(t: ^testing.T) {
	font := build_mono_font()
	defer destroy_mono_font(&font)
	pixels := bake_mono(&font, 1)
	defer delete(pixels)
	win := platform.Window{width = 600, height = 400, scale = 120}
	ctx: Context
	init_context(&ctx, &font)
	defer destroy_context(&ctx)

	caret: headless.Caret
	area_buf: [64]u8
	area_used := 0
	ta: Text_Area
	defer destroy_text_area(&ta)
	drag: headless.Column_Drag
	offset: i16
	pan: headless.Pan

	Case :: struct {
		x, y: f32,
		down: bool,
		want: Cursor,
	}
	cases := [?]Case{
		{5, 5, false, .Default},
		{40, 25, false, .Text},       // over entry
		{5, 5, false, .Default},      // back to empty canvas
		{40, 90, false, .Text},       // over text_area
		{5, 5, false, .Default},      // back to empty canvas
		{40, 175, false, .Pointer},   // over hyperlink
		{292, 20, false, .Resize_EW}, // over column_edge grip
		{5, 5, false, .Default},      // back to empty canvas
		{400, 250, true, .Grabbing},  // dragging pan_gesture
		{5, 5, false, .Default},      // released back to default
	}
	for c in cases {
		input := headless.Input{
			mouse_inside  = true,
			mouse_x       = c.x,
			mouse_y       = c.y,
			mouse_down    = c.down,
			mouse_pressed = c.down,
			press_x       = c.x,
			press_y       = c.y,
		}
		begin_frame(&ctx, &win, &input)
		_, _ = entry(&ctx, {20, 10, 180, 32}, "hello", false, &caret, id = 1)
		_ = text_area(&ctx, {20, 60, 180, 80}, area_buf[:], &area_used, &ta)
		_ = hyperlink(&ctx, {20, 160, 120, 28}, "Open", id = 2)
		_, _, _ = column_edge(&ctx, &drag, 1, &offset, 300, 100, 500, 0)
		headless.pan_gesture(&ctx.frame, &pan, {350, 200, 150, 150})
		testing.expectf(t, ctx.cursor == c.want, "at (%.0f,%.0f) got %v, want %v", c.x, c.y, ctx.cursor, c.want)
	}
}

// ASCII fast paths in measure_line, push_line and wrap must match
// multi-byte UTF-8, spacing, alignment and truncation identically.
@(test)
lines_fast_path_parity :: proc(t: ^testing.T) {
	atlas: Atlas
	defer delete(atlas.pixels)
	defer delete(atlas.mask.values)
	font: Font
	defer destroy_font(&font)
	used: [1+'…'/64]u64
	used['á'/64] |= 1 << ('á'%64)
	used['…'/64] |= 1 << ('…'%64)
	bake_font(&font, &atlas, mono_bytes, 14, 1, used[:])

	win := platform.Window{width = 400, height = 300, scale = 120}
	input: headless.Input
	renderer: gpu.Renderer
	ctx: Context
	init_context(&ctx, nil)
	defer destroy_context(&ctx)

	sample := "Skjár 123.45% — fast ASCII + UTF-8!"
	w := measure_line(&font, sample, 0.5)
	begin_frame(&ctx, &win, &input)
	adv, clipped := push_line(&ctx, &font, 10, 40, sample, 0xffffff, spacing = 0.5)
	quads, _ := end_frame(&ctx, &renderer)
	testing.expect(t, !clipped && abs(adv - w) < 1e-4)
	testing.expect(t, len(quads) > 20)

	// Verify mapped-buffer direct write emits identical quads to owned-buffer write.
	mapped: [128]gpu.UI_Quad
	begin_frame(&ctx, &win, &input)
	borrow_quads(&ctx, mapped[:])
	adv2, clipped2 := push_line(&ctx, &font, 10, 40, sample, 0xffffff, spacing = 0.5)
	quads2, _ := end_frame(&ctx, &renderer)
	testing.expect(t, !clipped2 && abs(adv2 - adv) < 1e-4 && len(quads2) == len(quads))
	for i in 0 ..< min(len(quads), len(quads2)) {
		testing.expect(t, quads[i] == quads2[i])
	}

	// Let the buffer run out at every letter, including where clipping
	// rewinds a prefix for the ellipsis. The next line must append at
	// the same position regardless of which buffer holds that prefix.
	for align in Align {
		for width in ([4]f32{w/3, w/2, w, w+30}) {
			expected: [128]gpu.UI_Quad
			n := 0
			for size in 0 ..= len(sample) {
				begin_frame(&ctx, &win, &input)
				if size != 0 do borrow_quads(&ctx, mapped[:size])
				_, cut := push_line(&ctx, &font, 165, 55, sample, 0xffffff, 0.5, width, align)
				push_line(&ctx, &font, 10, 75, sample, 0xffffff, 0.5, width, align, more = true)
				output, _ := end_frame(&ctx, &renderer)
				if !testing.expect(t, cut == (width < w) && len(output) <= len(expected)) do return
				if size == 0 {
					n = copy(expected[:], output)
					continue
				}
				if !testing.expect(t, len(output) == n) do return
				for quad, i in output do if !testing.expect(t, quad == expected[i]) do return
			}
		}
	}

	// Verify wrap handles ASCII spaces, explicit newlines and UTF-8 runs.
	begin_frame(&ctx, &win, &input)
	block := wrap(&ctx, "Skjár keeps one\npass layout fast across many words", 140, &font)
	lines := line_range(&ctx, block)
	testing.expect(t, block.count >= 4 && lines[0] == "Skjár keeps one")
	for line in lines {
		testing.expect(t, len(line) > 0)
	}
}
