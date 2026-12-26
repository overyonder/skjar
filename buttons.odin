package skjar

import "headless"

// All marks use the same rounded boxes and strokes as the UI.
// Place a custom mask in an icon_button with the returned colours.
Icon :: enum {
	None,
	List,
	Grid,
	Columns,
	Previous,
	Next,
	Down,
	Close,
	Menu,
	Plus,
	Minus,
	Play,
	Pause,
	Display,
	Sun,
	Moon,
	Check,
	Sliders,
	Library,
	Clock,
	Verified,
	Photo,
	Trophy,
	Download,
}

@(private)
@(rodata)
icon_name := [len(Icon)]string{
	"", "List", "Grid", "Columns", "Previous", "Next", "Down",
	"Close", "Menu", "Add", "Remove", "Play", "Pause", "Display",
	"Light", "Dark", "Check", "Settings", "Library", "Clock",
	"Verified", "Photo", "Achievements", "Download",
}

icon :: proc(
	ctx: ^Context,
	kind: Icon,
	x, y: f32,
	ink, fill: u32,
) {
	switch kind {
	case .None:
	case .List:
		for i in -1 ..= 1 do push_rect(ctx, x - 9, y + f32(i) * 6 - 0.75, 18, 1.5, ink)
	case .Grid:
		for i in 0 ..< 4 do push_rect(ctx, x - 7.5 + f32(i % 2) * 9, y - 7.5 + f32(i / 2) * 9, 6, 6, ink, 1)
	case .Columns:
		push_rect(
			ctx,
			x - 9.5,
			y - 7.5,
			19,
			15,
			fill,
			2,
			1.4,
			ink,
		)
		for i in 1 ..= 2 do push_rect(ctx, x - 9.5 + 6 * f32(i), y - 7.5, 1.4, 15, ink)
	case .Previous:
		stroke(ctx, x + 2.5, y - 5, x - 2.5, y, ink)
		stroke(ctx, x - 2.5, y, x + 2.5, y + 5, ink)
	case .Next:
		chevron(ctx, x - 2.5, y - 5, ink)
	case .Down:
		chevron(ctx, x - 4, y - 2, ink, true)
	case .Close:
		stroke(ctx, x - 5, y - 5, x + 5, y + 5, ink)
		stroke(ctx, x + 5, y - 5, x - 5, y + 5, ink)
	case .Menu:
		for i in -1 ..= 1 do circle(ctx, x + f32(i) * 6, y, 1.6, ink)
	case .Plus, .Minus:
		push_rect(ctx, x - 6, y - 1, 12, 2, ink, 1)
		if kind == .Plus do push_rect(ctx, x - 1, y - 6, 2, 12, ink, 1)
	case .Play:
		stroke(ctx, x - 5, y - 7.5, x + 7, y, ink)
		stroke(ctx, x + 7, y, x - 5, y + 7.5, ink)
		stroke(ctx, x - 5, y + 7.5, x - 5, y - 7.5, ink)
	case .Pause:
		push_rect(ctx, x - 5, y - 7, 3, 14, ink, 1)
		push_rect(ctx, x + 2, y - 7, 3, 14, ink, 1)
	case .Display:
		push_rect(ctx, x - 8, y - 7, 16, 11, fill, 2, 1.5, ink)
		push_rect(ctx, x - 1, y + 3, 2, 3, ink)
		push_rect(ctx, x - 5, y + 6, 10, 1.5, ink, 1)
	case .Sun:
		circle(ctx, x, y, 4, ink)
		for off in ([8][2]f32{{0, -7}, {5, -5}, {7, 0}, {5, 5}, {0, 7}, {-5, 5}, {-7, 0}, {-5, -5}}) {
			circle(ctx, x + off.x, y + off.y, 1.15, ink)
		}
	case .Moon:
		circle(ctx, x, y, 7, ink)
		circle(ctx, x + 3.5, y - 3.5, 6.5, fill)
	case .Check:
		stroke(ctx, x - 6, y - 1, x - 1, y + 4, ink)
		stroke(ctx, x - 1, y + 4, x + 7, y - 5, ink)
	case .Library:
		for i in 0 ..< 3 do push_rect(ctx, x - 9 + 5 * f32(i), y - 7 + f32(i % 2) * 3, 2, 14, ink, 1)
		stroke(ctx, x + 4, y - 6, x + 9, y + 7, ink, 2)
	case .Clock:
		push_rect(ctx, x - 9, y - 9, 18, 18, fill, 9, 1.6, ink)
		stroke(ctx, x, y - 5, x, y + 1, ink)
		stroke(ctx, x, y + 1, x + 4, y + 3, ink)
	case .Verified:
		push_rect(ctx, x - 9, y - 9, 18, 18, fill, 5, 1.6, ink)
		stroke(ctx, x - 5, y, x - 1, y + 4, ink, 1.8)
		stroke(ctx, x - 1, y + 4, x + 5, y - 4, ink, 1.8)
	case .Download:
		stroke(ctx, x, y - 9, x, y + 3, ink)
		stroke(ctx, x - 5, y - 2, x, y + 3, ink)
		stroke(ctx, x, y + 3, x + 5, y - 2, ink)
		push_rect(ctx, x - 9, y + 7, 18, 1.7, ink)
	case .Trophy:
		push_rect(ctx, x - 9, y - 6, 18, 8, fill, 4, 1.5, ink)
		push_rect(ctx, x - 6, y - 8, 12, 13, fill, 5, 1.5, ink)
		push_rect(ctx, x - 7, y - 8, 14, 1.5, ink)
		push_rect(ctx, x - 1, y + 4, 2, 5, ink)
		push_rect(ctx, x - 5, y + 8, 10, 1.5, ink)
	case .Photo:
		push_rect(ctx, x - 9, y - 8, 19, 16, fill, 3, 1.6, ink)
		circle(ctx, x - 3, y - 3, 2, ink)
		stroke(ctx, x - 7, y + 5, x - 2, y + 1, ink)
		stroke(ctx, x - 2, y + 1, x, y + 3, ink)
		stroke(ctx, x, y + 3, x + 4, y - 1, ink)
		stroke(ctx, x + 4, y - 1, x + 8, y + 3, ink)
	case .Sliders:
		for i in -1 ..= 1 {
			cy := y + f32(i) * 6
			push_rect(ctx, x - 9, cy - 0.75, 18, 1.5, ink, 1)
			circle(ctx, x + (i == 0 ? 4 : -4), cy, 2.5, ink)
		}
	}
}

Action :: struct {
	using state: headless.Interaction,
	ink, fill:   u32,
}

icon_button :: proc(
	ctx: ^Context,
	r: headless.Rect,
	kind: Icon,
	on := false,
	id: u64 = 0,
	enabled := true,
	framed := false,
	title := "",
	font: ^Font = nil,
	muted := false,
) -> (
	a: Action,
) {
	if ctx.reader != nil {
		headless.describe(ctx, .Button, title != "" ? title : icon_name[int(kind)], on)
	}
	a.state = headless.pressable(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		id,
		enabled,
	)
	p := &ctx.theme.palette
	a.pressed &= enabled
	hot := (a.hovered || a.focused) && enabled
	a.ink =
		!enabled || muted ? p[.Muted] : on || hot ? p[.Accent] : p[.Secondary]
	if framed {
		a.fill = control_fill(
			ctx,
			r.x,
			r.y,
			p[.Chip],
			hot,
			on,
			p[.Hover],
			id,
		)
		push_rect(
			ctx,
			r.x,
			r.y,
			r.w,
			r.h,
			a.fill,
			5,
			1,
			hot || on ? p[.Accent] : p[.Border],
		)
	} else {
		highlight(
			ctx,
			r.x,
			r.y,
			r.w,
			r.h,
			hot,
			on,
			identity = id,
		)
		a.fill =
			on ? p[.Selection] : hot ? p[.Hover] : p[.Canvas]
	}
	at := r.w / 2
	if kind == .None {
		if title != "" do caption(ctx, font, r.x, r.y, r.w, r.h, title, !enabled || muted ? p[.Muted] : on ? p[.Accent] : p[.Text])
		return
	}
	if title != "" {
		at = 24
		label(
			ctx,
			{r.x + 43, r.y, r.w - 50, r.h},
			title,
			enabled && !muted ? p[.Text] : p[.Muted],
			font,
		)
	}
	icon(ctx, kind, r.x + at, r.y + r.h / 2, a.ink, a.fill)
	return
}

split_button :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title: string,
	font: ^Font = nil,
	open := false,
	id: u64 = 0,
) -> (
	pressed, menu: bool,
) {
	w := min(r.w, r.h)
	pressed = button(
		ctx,
		r.x,
		r.y,
		max(0, r.w - w - 2),
		r.h,
		title,
		primary = true,
		font = font,
		id = id,
	)
	menu =
		icon_button(ctx, {r.x + r.w - w, r.y, w, r.h}, .Down, open, id != 0 ? id + 1 : 0, framed = true).pressed
	return
}

keycap :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: string,
	font: ^Font = nil,
) {
	p := &ctx.theme.palette
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		p[.Chip],
		4,
		1,
		p[.Outline],
	)
	label(ctx, r, value, p[.Secondary], font, .Center)
}

hyperlink :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: string,
	font: ^Font = nil,
	id: u64 = 0,
	enabled := true,
	tone: Tag = .Accent,
	more := false,
) -> headless.Interaction {
	p := &ctx.theme.palette
	if ctx.reader != nil do headless.describe(ctx, .Link, value)
	state := headless.pressable(
		ctx,
		r.x - 5,
		r.y,
		r.w + 10,
		r.h,
		id,
		enabled,
	)
	state.pressed &= enabled
	if enabled && state.hovered do headless.set_cursor(&ctx.frame, .Pointer)
	on := enabled && (state.hovered || state.focused)
	ink := !enabled ? p[.Muted] : on ? p[.Text] : p[tone]
	area := r
	if more {
		area.w -= 19
		chevron(
			ctx,
			r.x + r.w - 9,
			r.y + r.h / 2 - 5,
			on ? p[.Accent] : p[.Secondary],
		)
	}
	label(ctx, area, value, ink, font)
	if on && value != "" do push_rect(ctx, r.x, r.y + r.h / 2 + 8, min(area.w, text_width(ctx, value, font)), 1, ink)
	return state
}

radio :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title: string,
	on: bool,
	font: ^Font = nil,
	id: u64 = 0,
	detail: ^Paragraph = nil,
	hovered: ^bool = nil,
) -> bool {
	if ctx.reader != nil do headless.describe(ctx, .Radio, title, on)
	state := headless.pressable(ctx, r.x, r.y, r.w, r.h, id)
	if hovered != nil do hovered^ = state.hovered
	p := &ctx.theme.palette
	edge :=
		on || state.focused ? p[.Accent] : state.hovered ? p[.Text] : p[.Scroll_Thumb]
	mark := r
	ink := p[.Text]
	if detail != nil {
		highlight(
			ctx,
			r.x,
			r.y,
			r.w,
			r.h,
			state.hovered || state.focused,
			on,
			7,
			id,
		)
		mark = {r.x + 14, r.y, r.w - 23, 42}
		ink = on ? p[.Accent] : p[.Text]
	}
	mid := mark.y + mark.h / 2
	circle(ctx, mark.x + 9, mid, 8, p[.Field], 1.5, edge)
	k := reaction(ctx, r.x, r.y, .Check, on, id)
	if k > 0 do circle(ctx, mark.x + 9, mid, k * 4, p[.Accent])
	pad := detail == nil ? f32(25) : 30
	label(
		ctx,
		{mark.x + pad, mark.y, mark.w - pad, mark.h},
		title,
		ink,
		font,
	)
	if detail != nil {
		y := r.y + 49
		paragraph(ctx, mark.x + pad, &y, detail^, p[.Secondary])
	}
	return state.pressed
}

Group :: enum {
	Buttons,
	Segments,
	Tabs,
	Radio,
	Navigation,
	Toolbar,
}

// Use the item at the returned index for a stacked page, or
// bind it to application state. All sizes come from the parent.
button_group :: proc(
	ctx: ^Context,
	r: headless.Rect,
	items: []string,
	selected: int,
	style: Group = .Buttons,
	font: ^Font = nil,
	strong: ^Font = nil,
	icons: []Icon = nil,
	axis: headless.Axis = .Horizontal,
	gap: f32 = 0,
	widths: []f32 = nil,
	labels: []string = nil,
	id: u64 = 0,
) -> (
	chosen, hovered: int,
) {
	count := max(len(items), len(icons))
	assert(
		(len(items) == 0 || len(items) == count) &&
		(len(icons) == 0 || len(icons) == count),
	)
	assert(len(widths) == 0 || len(widths) == count)
	chosen, hovered = -1, -1
	area := r
	if style == .Segments do area = panel(ctx, r, .Sidebar, padding = 3, radius = 6, border = 1)
	cells := headless.strip(area, axis, count, gap)
	for i in 0 ..< count {
		cell: headless.Rect
		if len(widths) > 0 do cell = headless.take(&cells, 0, widths[i])
		else do cell = headless.take(&cells)
		if cell.w <= 0 || cell.h <= 0 do break
		name := len(items) > 0 ? items[i] : ""
		key := id == 0 ? 0 : id + u64(i)
		on := i == selected
		face := on && strong != nil ? strong : font
		if ctx.reader != nil && i < len(labels) do headless.describe(ctx, style == .Tabs ? .Tab : .Radio, labels[i], on)
		switch style {
		case .Buttons:
			over: bool
			if button(ctx, cell.x, cell.y, cell.w, cell.h, name, active = on, id = key, font = face, hovered = &over) do chosen = i
			if over do hovered = i
		case .Toolbar:
			mark := len(icons) > 0 ? icons[i] : Icon.None
			a := icon_button(
				ctx,
				cell,
				mark,
				on,
				key,
				title = name,
				font = face,
			)
			if a.pressed do chosen = i
			if a.hovered do hovered = i
		case .Radio:
			over: bool
			if radio(ctx, cell, name, on, face, key, hovered = &over) do chosen = i
			if over do hovered = i
		case .Segments, .Tabs, .Navigation:
			mark := len(icons) > 0 ? icons[i] : Icon.None
			s := group_item(
				ctx,
				cell,
				name,
				on,
				face,
				key,
				mark,
				style,
			)
			if s.hovered do hovered = i
			if s.pressed do chosen = i
		}
	}
	return
}

// Use a single tab for variable-width or conditional pages.
tab :: #force_inline proc(
	ctx: ^Context,
	r: headless.Rect,
	title: string,
	on: bool,
	font: ^Font = nil,
	id: u64 = 0,
) -> headless.Interaction {
	return group_item(ctx, r, title, on, font, id, .None, .Tabs)
}

@(private)
group_item :: proc(
	ctx: ^Context,
	r: headless.Rect,
	name: string,
	on: bool,
	face: ^Font,
	key: u64,
	mark: Icon,
	style: Group,
) -> headless.Interaction {
	p := &ctx.theme.palette
	cell := r
	if ctx.reader != nil {
		headless.describe(ctx, style == .Tabs ? .Tab : .Radio, name == "" ? icon_name[int(mark)] : name, on)
	}
	s := headless.pressable(
		ctx,
		cell.x,
		cell.y,
		cell.w,
		cell.h,
		key,
	)
	hot := s.hovered || s.focused
	ink := on ? p[.Accent] : hot ? p[.Text] : p[.Secondary]
	bg := on ? p[.Selection] : hot ? p[.Hover] : p[.Sidebar]
	if style == .Tabs {
		if on || hot do push_rect(ctx, cell.x + 4, cell.y + cell.h - 2, cell.w - 8, 2, ink)
	} else {
		highlight(
			ctx,
			cell.x,
			cell.y,
			cell.w,
			cell.h,
			hot,
			on,
			5,
			key,
		)
	}
	align: Align = style == .Navigation ? .Left : .Center
	if style == .Navigation do cell = headless.inset(cell, 12, 0)
	if mark != .None {
		if name == "" {
			x := cell.x + (align == .Left ? 9 : cell.w / 2)
			icon(ctx, mark, x, cell.y + cell.h / 2, ink, bg)
			return s
		}
		tw := text_width(ctx, name, face)
		if cell.w >= tw + 34 {
			x :=
				cell.x +
				(align == .Left ? 9 : (cell.w - tw) / 2 - 5)
			icon(ctx, mark, x, cell.y + cell.h / 2, ink, bg)
			cell.x += 25
			cell.w -= 25
		}
	}
	label(ctx, cell, name, ink, face, align)
	return s
}

switch_row :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title, subtitle: string,
	on: bool,
	font: ^Font = nil,
	small: ^Font = nil,
) -> bool {
	p := &ctx.theme.palette
	if ctx.reader != nil do headless.describe(ctx, .Check, title, on, subtitle)
	state := headless.pressable(
		ctx,
		r.x - 6,
		r.y,
		r.w + 12,
		r.h,
	)
	highlight(ctx, r.x - 6, r.y, r.w + 12, r.h, state.hovered)
	mid := r.y + r.h / 2
	label(
		ctx,
		{
			r.x,
			mid - 11 - (subtitle == "" ? 0 : 11),
			r.w - 44,
			22,
		},
		title,
		p[.Text],
		font,
	)
	if subtitle != "" do label(ctx, {r.x, mid, r.w - 44, 22}, subtitle, p[.Secondary], small)
	toggle_knob(ctx, r.x + r.w - 32, mid - 8, on)
	return state.pressed
}

check_button :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title: string,
	on: bool,
	font: ^Font = nil,
	mixed := false,
) -> headless.Interaction {
	p := &ctx.theme.palette
	if ctx.reader != nil {
		headless.describe(ctx, .Check, title, on, mixed = mixed)
	}
	state := headless.pressable(ctx, r.x, r.y, r.w, r.h)
	fill := control_fill(
		ctx,
		r.x,
		r.y,
		p[.Chip],
		state.hovered,
		on,
		p[.Hover],
	)
	push_rect(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		fill,
		5,
		1,
		state.hovered || on ? p[.Accent] : p[.Border],
	)
	checkbox_mark(ctx, r.x + 12, r.y + (r.h - 15) * 0.5, 15, on, mixed)
	label(
		ctx,
		{r.x + 36, r.y, r.w - 43, r.h},
		title,
		on ? p[.Accent] : p[.Text],
		font,
	)
	return state
}
