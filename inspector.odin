package skjar

import "headless"

// Store borrowed lines, not widgets. Keep titles and values alive until
// the next rebuild. Changing the data revision, font or width reflows once.
Inspector :: struct {
	rows:          [dynamic]Property,
	revision:      u64,
	width, column: f32,
	small, font:   ^Font,
	previous:      string,
	ready:         bool,
}

Property :: struct {
	title, value: string,
	inset:        f32,
}

prepare_inspector :: proc(
	view: ^Inspector,
	revision: u64,
	width, column: f32,
	small: ^Font = nil,
	font: ^Font = nil,
) -> bool {
	if view.ready && view.width == width && view.column == column && view.revision == revision && view.small == small && view.font == font do return false
	clear(&view.rows)
	view^ = {
		rows     = view.rows,
		ready    = true,
		revision = revision,
		width    = width,
		column   = column,
		small    = small,
		font     = font,
	}
	return true
}

destroy_inspector :: proc(view: ^Inspector) {
	delete(view.rows)
	view^ = {}
}

property :: proc(
	ctx: ^Context,
	view: ^Inspector,
	title, value: string,
) {
	if value == "" do return
	heading := title == view.previous ? "" : title
	view.previous = title
	indent: f32
	if title != "" {
		if view.width >= view.column + 24 &&
		   text_width(ctx, title, view.small) + 9 <=
			   view.column {
			indent = view.column
		} else if heading != "" {
			append(&view.rows, Property{title = heading})
			heading = ""
		}
	}
	block := wrap(
		ctx,
		value,
		max(1, view.width - indent),
		view.font,
	)
	for line in line_range(ctx, block) {
		append(&view.rows, Property{heading, line, indent})
		heading = ""
	}
	resize(&ctx.lines, block.first)
}

// The first baseline can be above the clip. Skip directly to the
// visible lines even when a single value spans a whole document.
inspector :: proc(
	ctx: ^Context,
	view: ^Inspector,
	x, y: f32,
	leading := f32(23),
) {
	if leading <= 0 || len(view.rows) == 0 do return
	clip := ctx.clips[headless.current_clip_idx(ctx)]
	first := max(0, int((clip.y - y) / leading) - 1)
	end := min(
		len(view.rows),
		int((clip.y + clip.h - y) / leading) + 2,
	)
	if end <= first do return
	p := &ctx.theme.palette
	for line, i in view.rows[first:end] {
		top := y + f32(first + i) * leading - leading * 0.5 - 5
		if line.title != "" do label(ctx, {x, top, line.inset > 0 ? line.inset - 8 : view.width, leading}, line.title, p[.Secondary], view.small)
		if line.value != "" do label(ctx, {x + line.inset, top, view.width - line.inset, leading}, line.value, p[.Text], view.font)
	}
}
