package main

import "core:fmt"
import ui "../.."

App :: struct {
	count:  int,
	search: ui.Editor(64),
	list:   ui.List,
}

main :: proc() {
	app: App
	ui.run({
		title = "Game library",
		id    = "library",
		size  = {480, 612},
	}, &app, draw)
}

// A six-digit ID starts with the prefix if it falls in this range.
// For example, 042 covers 042000 through 042999.
matching :: proc(prefix: string) -> (first, count: int) {
	if len(prefix) > 6 do return 0, 0
	count = 1_000_000
	for digit in prefix {
		if digit < '0' || digit > '9' do return 0, 0
		count /= 10
		first = first * 10 + int(digit - '0')
	}
	return first * count, count
}

draw :: proc(f: ^ui.Frame, app: ^App) {
	ui.theme(f, .Dark)
	body := ui.column(f, padding = 24, gap = 12)
	edit := ui.field(&body, &app.search, "First digits of game ID")
	if edit.changed do app.list = {}

	first, count := matching(ui.value(&app.search))
	buf: [48]byte
	ui.text(&body, fmt.bprintf(buf[:], "Row clicks %d", app.count))
	if count == 0 {
		ui.text(&body, "Use up to six digits.")
		return
	}

	rows := ui.rows(&body, &app.list, count, height = 48)
	defer ui.end_rows(&rows)
	for i in rows.first ..< rows.end {
		game := first + i
		r := ui.row(&rows, i, id = u64(game + 1))
		ui.text(&r, fmt.bprintf(buf[:], "Game %06d", game))
		ui.text(&r, fmt.bprintf(buf[:], "Shelf %d", game / 1000 + 1), .Muted)
		if r.pressed do app.count += 1
	}
}
