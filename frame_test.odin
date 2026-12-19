#+test
package skjar

import "core:fmt"
import "core:testing"
import "gpu"
import "headless"
import "platform"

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
