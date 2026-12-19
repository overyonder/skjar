// A full redraw of 576 visible controls on a moving pointer path.
// Run on a Wayland output at 144 Hz or faster with -define:PROFILE_UI=true.
package main

import ui ".."
import "../gpu"
import "../headless"
import "../platform"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:time"
import vk "vendor:vulkan"

FRAMES :: 2880
BUDGET :: time.Second / 144

draw :: proc(ctx: ^ui.Context, frame: int) {
	p := &ctx.theme.palette
	for row in 0 ..< 36 {
		for col in 0 ..< 16 {
			i := row * 16 + col
			x, y := f32(col * 90 + 2), f32(row * 25 + 1)
			on := (frame / 36 + i) % 2 == 0
			switch i % 6 {
			case 0:
				ui.button(
					ctx,
					x,
					y,
					86,
					23,
					"Action",
					active = on,
					id = u64(i + 1),
				)
			case 1:
				ui.checkbox(
					ctx,
					x + 35,
					y + 3,
					16,
					on,
					id = u64(i + 1),
				)
			case 2:
				ui.toggle_knob(ctx, x + 26, y + 3, on)
			case 3:
				ui.badge(
					ctx,
					x,
					y,
					86,
					23,
					"Ready",
					p[.Confirmed],
					p[.Confirmed_Tint],
				)
			case 4:
				ui.disclosure(
					ctx,
					x + 38,
					y + 11,
					on,
					p[.Text],
					u64(i + 1),
				)
			case 5:
				ui.progress_bar(
					ctx,
					x,
					y + 9,
					86,
					5,
					f32((frame + i) % 120) / 120,
				)
			}
		}
	}
}

report :: proc(name: string, times: []time.Duration) -> int {
	slice.sort(times)
	misses := 0
	for t in times do if t > BUDGET do misses += 1
	n := len(times)
	fmt.printf(
		"%s p50 %v  p99 %v  max %v  late %d/%d\n",
		name,
		times[(n - 1) / 2],
		times[(n - 1) * 99 / 100],
		times[n - 1],
		misses,
		n,
	)
	return misses
}

main :: proc() {
	if !measure() do os.exit(1)
}

measure :: proc() -> bool {
	win: platform.Window
	if err := platform.open_window(
		&win,
		"Skjár",
		"skjar-bench",
		1440,
		900,
	); err != .None {
		fmt.eprintln(platform.window_error_string(err))
		return false
	}
	defer platform.close_window(&win)
	t := &win.timing
	if !platform.PROFILE_UI || t.manager == 0 {
		fmt.eprintln(
			"Requires Wayland presentation feedback and -define:PROFILE_UI=true",
		)
		return false
	}
	t.timestamps = make([]u64, FRAMES)
	defer delete(t.timestamps)
	font := ui.build_mono_font()
	defer ui.destroy_mono_font(&font)
	ctx: ui.Context
	ui.init_context(&ctx, &font)
	defer ui.destroy_context(&ctx)
	r: gpu.Renderer
	if !ui.configure_mono(&ctx, &win, &r) do return false
	defer gpu.destroy_renderer(&r)
	fmt.println(
		gpu.renderer_device_name(&r),
		gpu.presentation_name(&r),
	)
	cpu, ready: [FRAMES]time.Duration
	gaps: [FRAMES - 1]time.Duration
	peak := 0
	for i in 0 ..< FRAMES {
		if win.width < 1440 || win.height < 900 do return false
		start := time.tick_now()
		input := headless.Input {
			mouse_inside = true,
			mouse_x      = f32(i % 16 * 90 + 44),
			mouse_y      = f32(i / 16 % 36 * 25 + 12),
		}
		ui.begin_frame(&ctx, &win, &input, &r)
		draw(&ctx, i)
		quads, clips := ui.end_frame(&ctx, &r)
		cpu[i] = time.tick_since(start)
		peak = max(peak, len(quads))
		slot := r.frame_index
		if gpu.draw_frame(&r, quads, clips) != .Presented do return false
		if vk.WaitForFences(r.device, 1, &r.in_flight_fences[slot], true, 2_000_000_000) != .SUCCESS do return false
		ready[i] = time.tick_since(start)
		free_all(context.temp_allocator)
		for t.callback != 0 ||
		    (i == 0 || i + 1 == FRAMES) &&
			    t.received + t.discarded < t.sent {
			win.needs_redraw = false
			if win.should_close || time.tick_since(start) > 2 * time.Second || !platform.wait_events(&win, &input, 500) do return false
			if win.resized && (i != 0 || !ui.configure_mono(&ctx, &win, &r)) do return false
		}
	}
	fmt.println(
		"peak quads",
		peak,
		"presented",
		t.received,
		"discarded",
		t.discarded,
	)
	if t.received != FRAMES || r.validation_errs != 0 do return false
	for &gap, i in gaps do gap = time.Duration(t.timestamps[i + 1] - t.timestamps[i])
	late := report("CPU", cpu[:])
	late += report("GPU complete", ready[:])
	late += report("Presentation", gaps[:])
	return late == 0
}
