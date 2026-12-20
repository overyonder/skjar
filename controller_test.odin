#+test
package skjar

import "core:mem"
import "core:testing"
import "core:time"
import "headless"
import "platform"

// Drive the same form from the keyboard and from controllers with
// opposite button layouts. A handled press cannot reach its shortcut.
@(test)
controller_form :: proc(t: ^testing.T) {
	Action :: enum {
		Save,
		Find,
	}
	bindings := [Action]Binding {
		.Save = {key = .Enter, pad = .Accept},
		.Find = {
			key = .F,
			modifiers = {.Ctrl},
			pad = .Right_Trigger,
		},
	}
	for layout in ([2]Pad_Layout{.Switch, .Xbox}) {
		ctx: Context
		defer destroy_context(&ctx)
		editor: Editor(16)
		p: Controller
		now := time.tick_now()
		ok := platform.pad_accept(layout)
		buttons := [?]Pad_Buttons {
			{.Up},
			{},
			{ok},
			{},
			{.Down},
			{},
			{ok},
			{},
			{.Start},
			{},
			{.Down},
			{ok},
			{ok},
			{},
			{.Right_Trigger},
			{},
			{},
			{},
		}
		saves, submits, finds := 0, 0, 0
		for b, step in buttons {
			i: Input
			if step == 15 {
				headless.key_event(&i, .Ctrl, true)
				tap(&i, .F)
				headless.key_event(&i, .Ctrl, false)
			}
			sample := Pad {
				held      = b,
				pressed   = b - p.sample.held,
				layout    = layout,
				connected = true,
				device    = 1,
			}
			if step == 16 do sample = {}
			if step == 17 {
				sample.device = 2
				sample.layout =
					.Xbox if layout == .Switch else .Switch
				sample.held = {.Down}
			}

			{
				context.allocator =
					mem.panic_allocator() if step > 0 else context.allocator
				context.temp_allocator =
					mem.panic_allocator() if step > 0 else context.temp_allocator
				f := frame(&ctx, {720, 520}, &i, now)
				controller_input(f, &p, sample, .Keyboard)
				c := column(f, padding = 16, gap = 12)
				a := actions(f, &bindings)
				name := field(&c, &editor, "Name", id = 5)
				if name.submitted do submits += 1
				if button(&c, "Save", id = 9) do saves += 1
				hint(&c, a, .Find, "Find")
				finish_controller(f)
				assert(!take_action(a, .Save))
				if take_action(a, .Find) do finds += 1
				assert(!take_action(a, .Find))
			}
			now = time.tick_add(now, 20 * time.Millisecond)
		}
		testing.expect(
			t,
			value(&editor) == "q" && !p.keyboard.open,
		)
		testing.expect(
			t,
			submits == 1 && saves == 1 && finds == 2,
		)
		testing.expect(t, p.timing.direction == {} && !p.active)
	}
}
