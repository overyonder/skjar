#+test
package skjar

import "core:testing"
import "core:time"
import "headless"

// The reader and pointer should produce the same actions on
// the same rows. Include a disabled row and a same-name swap
// between queuing a press and drawing its replacement.
@(test)
replay_row_actions :: proc(t: ^testing.T) {
	ctx: Context
	defer destroy_context(&ctx)
	reader := headless.new_reader()
	defer headless.destroy_reader(reader)
	names := [?]string{"First", "Second"}
	choices := [?]string{
		"First", "Second", "Filter", "Package", "Package", "Year",
	}
	for target, index in choices {
		use: headless.Accessible
		hits: [2]int
		for step in 0..<4 {
			list: headless.List
			input: headless.Input
			if step == 2 {
				r := use.bounds
				// The branch target extends behind the checkbox.
				input.mouse_pressed = true
				input.press_x = r.x+r.w*0.8
				input.press_y = r.y+r.h/2
			}
			frame(&ctx, {360,240}, &input, time.tick_now())
			ctx.reader = reader
			headless.reader_frame(reader, "List", 360,240,1)
			chosen := list_box(&ctx, {0,0,360,64}, &list, names[:])
			filter := check_row(
				&ctx, {0,64,360,38}, "Filter", "Active", "7",
				152, true,
			)
			fixed := check_row(
				&ctx, {0,102,360,38}, "Fixed", "", "",
				152, true, false,
			)
			key := step == 3 ? u64(88) : 77
			keep := false
			_, branch, _ := tree_row(
				&ctx, {0,140,360,30}, 1,0,false,true,false,
				&keep, title = "Package", key = key, mixed = true,
			)
			leaf := check_item(
				&ctx, {0,170,360,32}, 2, "Year", false,
			)
			headless.publish_reader(reader)
			s := &reader.public
			testing.expect(t, len(ctx.tab_order) == 0 && !fixed)
			outcome := [?]bool{
				chosen == 0, chosen == 1, filter,
				branch == .Toggle, branch == .Check, leaf == .Check,
			}
			for on, i in outcome {
				if !on do continue
				if step == 1 || step == 2 {
					testing.expect(t, i == index)
					hits[step-1] += 1
				} else do testing.expect(t, false)
			}
			if step != 0 && step != 2 do continue
			found := 0
			for item, i in s.items {
				name := headless.phrase(s, item.title)
				if name == "Fixed" {
					testing.expect(t, item.disabled && item.toggle == .On)
					testing.expect(t, !headless.request(reader, i, item.serial, .Press))
					continue
				}
				if !headless.readable_action(item) do continue
				if !testing.expect(t, found < len(choices)) do return
				testing.expect_value(t, name, choices[found])
				testing.expect(t, (found == 4) == (item.toggle == .Mixed))
				if found == index && step == 0 || found == 4 && step == 2 {
					use = item
					testing.expect(t, headless.request(reader, i, item.serial, .Press))
				}
				found += 1
			}
			testing.expect_value(t, found, len(choices))
		}
		testing.expectf(t, hits == [2]int{1,1}, "%s: %v", target, hits)
	}
}
