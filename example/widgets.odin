package main

import ui ".."
import "../headless"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import dt "core:time/datetime"

sample :: #load("main.odin", string)

Column :: enum {
	Name,
	Family,
	Mode,
}
Record :: [Column]string

Gallery :: struct {
	page, kind, cycles: int,
	gain, lo, hi:       f32,
	drag:               ui.Range_Drag,
	held, grid:         bool,
	date:               dt.Date,
	clock:              dt.Time,
	calendar:           headless.Calendar,
	list:               headless.List,
	drag_column:        headless.Column_Drag,
	widths:             [2]i16,
	data:               [COUNT]Record,
	edits:              map[^u8]string,
	order:              ui.Sort,
	draft:              [128]u8,
	editor:             headless.Cell_Editor,
	text:               ui.Text_Area,
	buf:                [len(sample) + 4096]u8,
	used:               int,
}

widgets :: proc() -> bool {
	g := Gallery {
		gain = 0.78,
		lo = 0.12,
		hi = 0.87,
		cycles = 3,
		grid = true,
		date = {2024, 2, 29},
		clock = {hour = 12, minute = 30},
	}
	defer ui.destroy_text_area(&g.text)
	defer delete(g.edits)
	defer for _, s in g.edits do delete(s)
	g.editor.draft = g.draft[:]
	g.order.column = -1
	for &record, i in g.data {
		name, family, _, light := preset(i)
		record = {
			.Name   = name,
			.Family = family,
			.Mode   = light ? "Light" : "Dark",
		}
	}
	g.used = copy(g.buf[:], sample)
	return ui.run(
		"Skjár  /  Widgets",
		"skjar-widgets",
		WIDTH,
		HEIGHT,
		&g,
		draw_gallery,
		close_on_escape = false,
	)
}

draw_gallery :: proc(ctx: ^ui.Context, g: ^Gallery) {
	if ctx.theme.preferences.mode == .System {
		ui.use_preset(&ctx.theme, "", false)
		ui.set_palette(&ctx.theme, false)
	}
	p := &ctx.theme.palette
	r := headless.centered(
		{0, 0, ctx.width, ctx.height},
		1080,
		680,
	)
	r = headless.inset(r, 24, 20)
	if r.w < 698 || r.h < 480 {
		ui.label(
			ctx,
			r,
			"Enlarge the window",
			p[.Text],
			align = .Center,
		)
		return
	}
	pages := [3]string{"Controls", "Table", "Editor"}
	ui.label(
		ctx,
		{r.x, r.y, 195, 48},
		"Skjár   /   Widgets",
		p[.Accent],
	)
	_, changed := ui.tabs(
		ctx,
		{r.x + r.w - 430, r.y, 430, 48},
		pages[:],
		&g.page,
		height = 48,
	)
	if changed do ctx.motion.scene = u64(g.page + 1)
	body := headless.Rect{r.x, r.y + 68, r.w, r.h - 120}
	hint := ""
	switch g.page {
	case 0:
		draw_controls(ctx, g, body)
		hint = "Drag the dial and range handles. Use the arrow keys to move the date."
	case 1:
		draw_table(ctx, g, body)
		hint = "Click a heading to sort. Select a cell and press Enter to edit. Esc cancels."
	case 2:
		ui.code_editor(
			ctx,
			body,
			g.buf[:],
			&g.used,
			&g.text,
			token,
		)
		hint = "Edit this copy of the theme browser. Tab indents. Ctrl+Enter leaves the editor."
	}
	ui.label(
		ctx,
		{r.x, r.y + r.h - 36, r.w, 36},
		hint,
		p[.Muted],
	)
}

draw_controls :: proc(
	ctx: ^ui.Context,
	g: ^Gallery,
	r: headless.Rect,
) {
	p := &ctx.theme.palette
	split := headless.strip(
		r,
		.Horizontal,
		2,
		gap = 20,
		weight = 2.35,
	)
	left := ui.group_box(
		ctx,
		headless.take(&split, 1.35),
		"Waveform",
		padding = 18,
	)
	right := ui.group_box(
		ctx,
		headless.take(&split),
		"Date and time",
		padding = 18,
	)
	time, dates := headless.partition(
		right,
		.Vertical,
		42,
		true,
	)
	dates.h -= 16
	ui.calendar(ctx, dates, &g.calendar, &g.date)
	ui.time_picker(ctx, time, &g.clock)
	controls, graph := headless.partition(
		left,
		.Vertical,
		174,
		true,
	)
	graph.h -= 10
	ui.panel(ctx, graph, .Field, radius = 5)
	graph = headless.inset(graph, 14, 12)
	if g.grid {
		for i in 1 ..< 8 do ui.separator(ctx, {graph.x + graph.w * f32(i) / 8, graph.y, 1, graph.h}, .Divider)
		for i in 1 ..< 4 do ui.separator(ctx, {graph.x, graph.y + graph.h * f32(i) / 4, graph.w, 1}, .Divider)
	}
	samples: [96]f32 = ---
	for &s, i in samples {
		t := f32(i) / f32(len(samples) - 1)
		s = math.sin(t * math.TAU * f32(g.cycles)) * g.gain
	}
	ui.plot(
		ctx,
		graph,
		samples[:],
		-1,
		1,
		p[.Accent],
		ui.Plot(g.kind),
		2.5,
	)
	x, y, w := controls.x, controls.y, controls.w
	ui.range_slider(
		ctx,
		{x + 14, y, w - 28, 28},
		&g.lo,
		&g.hi,
		&g.drag,
	)
	if g.lo > 0 do ui.push_rect(ctx, graph.x, graph.y, g.lo * graph.w, graph.h, p[.Canvas], alpha = 179)
	if g.hi < 1 do ui.push_rect(ctx, graph.x + g.hi * graph.w, graph.y, (1 - g.hi) * graph.w, graph.h, p[.Canvas], alpha = 179)
	ui.dial(ctx, {x, y + 49, 54, 54}, &g.gain, &g.held)
	ui.label(
		ctx,
		{x + 70, y + 49, w - 205, 54},
		fmt.tprintf("Gain %.0f%%", g.gain * 100),
		p[.Text],
	)
	ui.spinbox(
		ctx,
		{x + w - 124, y + 56, 124, 40},
		&g.cycles,
		1,
		12,
	)
	names := [2]string{"Line", "Bars"}
	choice, _ := ui.button_group(
		ctx,
		{x, y + 130, w - 135, 40},
		names[:],
		g.kind,
		.Segments,
	)
	if choice >= 0 do g.kind = choice
	if ui.switch_row(ctx, {x + w - 109, y + 130, 102, 40}, "Grid", "", g.grid) do g.grid = !g.grid
}

draw_table :: proc(
	ctx: ^ui.Context,
	g: ^Gallery,
	r: headless.Rect,
) {
	headers := Record {
		.Name   = "Name",
		.Family = "Family",
		.Mode   = "Mode",
	}
	base := [Column]f32 {
		.Name   = 140,
		.Family = 140,
		.Mode   = 110,
	}
	weights := [Column]f32 {
		.Name   = 3,
		.Family = 2,
		.Mode   = 1,
	}
	start: int
	cols, _, _ := ui.columns(
		ctx,
		&g.drag_column,
		g.widths[:],
		r.x,
		r.y,
		r.w - ui.SCROLL_W,
		bit_set[Column]{.Name, .Family, .Mode},
		&start,
		base,
		weights,
		base,
		0,
	)
	change, sort := ui.table(
		ctx,
		r,
		&g.list,
		&cols,
		g.data[:],
		&headers,
		&g.order,
		&g.editor,
		dragging = g.drag_column.active,
	)
	if change.changed {
		// Cells move when sorted. Keep ownership with the string.
		cell := &g.data[change.row][Column(change.column)]
		if old, ok := g.edits[raw_data(cell^)]; ok {
			delete_key(&g.edits, raw_data(old))
			delete(old)
		}
		cell^ = strings.clone(change.value)
		if len(cell^) > 0 do g.edits[raw_data(cell^)] = cell^
		if !sort && g.order.column == change.column do g.order.column = -1
	}
	if sort {
		less :: proc(a, b: Record, user: rawptr) -> bool {
			by := (^ui.Sort)(user)
			key := Column(by.column)
			return(
				by.descending ? a[key] > b[key] : a[key] < b[key] \
			)
		}
		slice.sort_by_with_data(g.data[:], less, &g.order)
		g.list = {}
	}
}

// A tiny example lexer. Skjár calls it only for tokens in view.
token :: proc(s: string, offset: int) -> (int, ui.Tag) {
	if strings.has_prefix(s, "//") do return len(s), .Muted
	if s[0] == '"' {
		for i in 1 ..< len(s) do if s[i] == '"' do return i + 1, .Confirmed
		return len(s), .Confirmed
	}
	if s[0] >= '0' && s[0] <= '9' do return 1, .Override
	n := 0
	for c in transmute([]u8)s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '_') do break
		n += 1
	}
	switch s[:n] {
	case "package",
	     "import",
	     "proc",
	     "return",
	     "if",
	     "else",
	     "for",
	     "struct",
	     "defer",
	     "do":
		return n, .Accent
	}
	return max(1, n), .Text
}
