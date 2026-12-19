package main

import skjar ".."
import "../gpu"
import "../headless"
import "../platform"
import "core:fmt"

// Count the commands for the same viewport of the demo at
// different list sizes. No window, driver or GPU is involved.
measure :: proc() {
	font := skjar.build_mono_font()
	defer skjar.destroy_mono_font(&font)
	pixels := skjar.bake_mono(&font, 1)
	defer delete(pixels)
	ctx: skjar.Context
	skjar.init_context(&ctx, &font)
	defer skjar.destroy_context(&ctx)
	win := platform.Window {
		width  = WIDTH,
		height = HEIGHT,
		scale  = platform.SCALE_UNIT,
	}
	input: headless.Input
	browser: Browser
	fmt.println("Rows   Visible   Quads   Clips   Bytes")
	for count in ([3]int{COUNT, 10_000, LONG}) {
		browser.count = count
		skjar.begin_frame(&ctx, &win, &input)
		first, end := list(
			&ctx,
			&browser,
			WIDTH - 312,
			HEIGHT - TOP - FOOT,
		)
		quads, clips := len(ctx.quads), len(ctx.clips)
		bytes :=
			quads * size_of(gpu.UI_Quad) +
			clips * size_of(headless.Rect)
		fmt.printf(
			"%d   %d   %d   %d   %d\n",
			count,
			end - first,
			quads,
			clips,
			bytes,
		)
	}
}
