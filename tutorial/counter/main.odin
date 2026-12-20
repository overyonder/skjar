package main

import "core:fmt"
import ui "../.."

App :: struct {
	count: int,
}

main :: proc() {
	app: App
	ui.run({
		title = "Counter",
		id    = "counter",
		size  = {360, 124},
	}, &app, draw)
}

draw :: proc(f: ^ui.Frame, app: ^App) {
	ui.theme(f, .Dark)
	body := ui.column(f, padding = 24, gap = 12)
	if ui.button(&body, "Add one", .Primary) {
		app.count += 1
	}
	buf: [48]byte
	ui.text(&body, fmt.bprintf(buf[:], "Count %d", app.count))
}
