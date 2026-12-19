// Browse the bundled themes. The large list repeats the same
// choices, so one million rows need no extra palette storage.
package main

import skjar ".."
import "../headless"
import "core:fmt"
import "core:os"
import "core:strings"

COUNT  :: len(skjar.TINTED) + 2
LONG   :: 1_000_000
ROW    :: 48
WIDTH  :: 1000
HEIGHT :: 624
TOP    :: 122
FOOT   :: 70

Browser :: struct {
	count, selected: int,
	offset:          int,
	scroll:          headless.Scroll,
	swatches:        [COUNT]skjar.Palette,
}

main :: proc() {
	if len(os.args) == 2 && os.args[1] == "--widgets" {
		if !widgets() do os.exit(1)
		return
	}
	if len(os.args) == 2 && os.args[1] == "--measure" {
		measure()
		return
	}

	browser := Browser {
		count = COUNT,
	}
	if !skjar.run(
		"Skjár",
		"skjar",
		WIDTH,
		HEIGHT,
		&browser,
		draw,
	) {
		os.exit(1)
	}
}

// --- Theme selection ------------------------------------------

preset :: proc(
	row: int,
) -> (
	name, family, key: string,
	light: bool,
) {
	i := row % COUNT
	if i < 2 {
		return i == 0 ? "ArcPLATO Dark" : "ArcPLATO Light",
			"Skjár",
			"",
			i == 1
	}
	s := &skjar.TINTED[i - 2]
	group, _, _ := strings.partition(s.key, "/")
	return s.name, group, s.key, s.light
}

choose :: proc(ctx: ^skjar.Context, b: ^Browser, row: int) {
	_, _, key, light := preset(row)
	if skjar.use_preset(&ctx.theme, key, light) {
		b.selected = row
	}
}

navigate :: proc(ctx: ^skjar.Context, b: ^Browser, h: f32) {
	rows := max(1, int(h) / ROW)
	next := b.selected
	for key in headless.input_keys(ctx.input) {
		#partial switch key {
		case .Home:
			next = 0
		case .End:
			next = b.count - 1
		case .Up:
			next -= 1
		case .Down:
			next += 1
		case .Page_Up:
			next -= rows
		case .Page_Down:
			next += rows
		}
	}
	next = clamp(next, 0, b.count - 1)
	if next != b.selected {
		choose(ctx, b, next)
		b.offset = clamp(
			b.offset,
			(next + 1) * ROW - int(h),
			next * ROW,
		)
	}
}

// --- Window ---------------------------------------------------

draw :: proc(ctx: ^skjar.Context, b: ^Browser) {
	w, h := ctx.width, ctx.height
	if ctx.theme.preferences.mode == .System {
		choose(ctx, b, 0)
		skjar.set_palette(&ctx.theme, false)
	}
	p := &ctx.theme.palette
	if w < 390 || h < TOP + FOOT + ROW {
		skjar.push_text(
			ctx,
			16,
			16,
			"Enlarge the window",
			p[.Text],
		)
		return
	}

	// The same two buttons work with the pointer and Tab.
	skjar.push_rect(ctx, 0, 0, w, 78, p[.Sidebar])
	for i in 0 ..< 4 {
		skjar.push_rect(
			ctx,
			28 + f32(i % 2) * 15,
			25 + f32(i / 2) * 15,
			12,
			12,
			i == 3 ? p[.Text] : p[.Accent],
			2,
		)
	}
	if w >= 482 do skjar.push_text(ctx, 72, 29, "Skjár", p[.Text])
	if w >= 670 {
		skjar.push_text(ctx, 142, 29, "/  Themes", p[.Muted])
	}
	for count, i in ([2]int{COUNT, LONG}) {
		label :=
			i == 0 ? fmt.tprintf("%d themes", COUNT) : "1,000,000 rows"
		x := i == 0 ? w - 324 : w - 188
		width := i == 0 ? 126 : 164
		if skjar.button(
			   ctx,
			   x,
			   20,
			   f32(width),
			   38,
			   label,
			   active = count == b.count,
			   id = u64(i + 1),
		   ) &&
		   count != b.count {
			b.count = count
			b.selected %= COUNT
			b.offset = max(0, (b.selected - 2) * ROW)
			b.scroll = {}
			ctx.animating = true
		}
	}

	height := h - TOP - FOOT
	navigate(ctx, b, height)
	width := w
	if w >= 840 {
		width -= 312
		inspector(ctx, b, width, h)
	}
	skjar.push_text(ctx, 28, 91, "Theme", p[.Muted])
	if width > 560 {
		skjar.push_text(
			ctx,
			width - 325,
			91,
			"Family",
			p[.Muted],
		)
	}
	skjar.push_text(ctx, width - 207, 91, "Palette", p[.Muted])
	skjar.push_rect(ctx, 0, TOP - 1, width, 1, p[.Border])

	first, end := list(ctx, b, width, height)
	skjar.push_rect(ctx, 0, h - FOOT, width, 1, p[.Border])
	status := fmt.tprintf(
		"%s–%s of %s",
		skjar.comma(first + 1),
		skjar.comma(end),
		skjar.comma(b.count),
	)
	skjar.push_text(ctx, 28, h - 43, status, p[.Text])
	if width > 560 {
		rows := fmt.tprintf("%d rows drawn", end - first)
		skjar.push_text(
			ctx,
			width - 168,
			h - 43,
			rows,
			p[.Accent],
		)
	}
}

// --- Virtual list ---------------------------------------------

list :: proc(
	ctx: ^skjar.Context,
	b: ^Browser,
	w, h: f32,
) -> (
	first, end: int,
) {
	at := skjar.scroll_area(
		ctx,
		&b.scroll,
		&b.offset,
		0,
		TOP,
		w,
		h,
		b.count * ROW,
	)
	top: f32
	first, end, top = headless.visible_rows(at, h, ROW, b.count)
	width := w - skjar.SCROLL_W
	headless.push_clip(ctx, 0, TOP, width, h)
	defer headless.pop_clip(ctx)
	for i in first ..< end {
		row(
			ctx,
			b,
			i,
			TOP + top + f32((i - first) * ROW),
			width,
		)
	}
	return
}

row :: proc(
	ctx: ^skjar.Context,
	b: ^Browser,
	i: int,
	y, w: f32,
) {
	state := headless.pressable(ctx, 0, y, w, ROW, u64(i + 3))
	if state.pressed do choose(ctx, b, i)
	p := &ctx.theme.palette
	base := i % 2 == 0 ? p[.Canvas] : p[.Alternate]
	bg := skjar.control_fill(
		ctx,
		0,
		y,
		base,
		state.hovered,
		b.selected == i,
		p[.Hover],
		u64(i),
	)
	skjar.push_rect(ctx, 0, y, w, ROW, bg)
	if b.selected == i || state.focused {
		tint := state.focused ? p[.Text] : p[.Accent]
		skjar.push_rect(ctx, 0, y + 5, 4, ROW - 10, tint, 2)
	}

	name, family, key, light := preset(i)
	max_w := w - 236
	if w + skjar.SCROLL_W > 560 {
		skjar.push_text(
			ctx,
			w - 308,
			y + 14,
			family,
			p[.Secondary],
		)
		max_w -= 116
	}
	skjar.push_text(ctx, 28, y + 14, name, p[.Text], max_w)
	colours := &b.swatches[i % COUNT]
	if colours[.Text] == colours[.Canvas] {
		colours^ = skjar.palette_for(key, light)
	}
	tags :: [?]skjar.Tag {
		.Sidebar,
		.Panel,
		.Outline,
		.Muted,
		.Text,
		.Accent,
		.Confirmed,
		.Override,
		.Excluded,
	}
	for tag, j in tags {
		skjar.push_rect(
			ctx,
			w - 190 + f32(j) * 20,
			y + 12,
			17,
			24,
			colours[tag],
			3,
		)
	}
}

inspector :: proc(ctx: ^skjar.Context, b: ^Browser, x, h: f32) {
	p := &ctx.theme.palette
	skjar.push_rect(ctx, x, 78, 312, h - 78, p[.Panel])
	skjar.push_rect(ctx, x, 78, 1, h - 78, p[.Border])
	name, _, _, _ := preset(b.selected)
	left := x + 25
	skjar.push_text(ctx, left, 105, "Selected theme", p[.Muted])
	skjar.push_text(ctx, left, 135, name, p[.Text], 262)
	if h < 345 do return
	skjar.push_rect(
		ctx,
		left,
		178,
		262,
		100,
		p[.Canvas],
		6,
		1,
		p[.Border],
	)
	skjar.push_text(
		ctx,
		left + 20,
		200,
		"Text on canvas",
		p[.Text],
	)
	ratio := skjar.contrast(p[.Text], p[.Canvas])
	skjar.push_text(
		ctx,
		left + 20,
		233,
		fmt.tprintf("%.2f:1", ratio),
		p[.Accent],
	)
	tags :: [?]skjar.Tag {
		.Canvas,
		.Text,
		.Accent,
		.Confirmed,
		.Override,
		.Excluded,
	}
	for tag, j in tags {
		y := 306 + f32(j) * 38
		if y + 28 > h - FOOT do break
		skjar.push_rect(ctx, left, y, 22, 22, p[tag], 4)
		skjar.push_text(
			ctx,
			left + 36,
			y + 1,
			fmt.tprint(tag),
			p[.Text],
		)
		skjar.push_text(
			ctx,
			left + 194,
			y + 1,
			fmt.tprintf("#%06X", p[tag]),
			p[.Secondary],
		)
	}
	if h >= 418 {
		if skjar.button(
			ctx,
			left,
			h - 54,
			262,
			38,
			"Reset",
			id = 3 + LONG,
		) {
			choose(ctx, b, 0)
			b.offset, b.scroll = 0, {}
		}
	}
}
