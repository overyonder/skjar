package skjar

import "core:strings"
import "headless"

TAG_NAMES := [Tag]string {
	.Canvas         = "Background",
	.Sidebar        = "Sidebar",
	.Panel          = "Panel",
	.Border         = "Border",
	.Divider        = "Divider",
	.Outline        = "Outline",
	.Alternate      = "Alternate row",
	.Hover          = "Row hover",
	.Selection      = "Selected row",
	.Field          = "Text field",
	.Chip           = "Control",
	.Chip_Hover     = "Control hover",
	.Accent         = "Accent",
	.Accent_Hover   = "Accent hover",
	.Accent_Tint    = "Accent background",
	.On_Accent      = "Text on accent",
	.Text           = "Text",
	.Secondary      = "Secondary text",
	.Muted          = "Muted text",
	.Confirmed      = "Confirmed",
	.Confirmed_Tint = "Confirmed background",
	.Override       = "Override",
	.Override_Tint  = "Override background",
	.Excluded       = "Excluded",
	.Excluded_Tint  = "Excluded background",
	.Scroll_Thumb   = "Scrollbar",
	.Scroll_Hover   = "Scrollbar hover",
	.Scroll_Track   = "Scrollbar track",
}

scheme_name :: proc(key: string, light: bool) -> string {
	if s := scheme_for(key, light); s != nil do return s.name
	return light ? "ArcPLATO Light" : "ArcPLATO Dark"
}

scheme_family :: proc(id: string) -> string {
	if strings.has_prefix(id, "base16/") do return "Base16"
	if strings.has_prefix(id, "base24/") do return "Base24"
	if strings.has_prefix(id, "tinted8/") do return "Tinted8"
	return "ArcPLATO"
}

palette_strip :: proc(
	ctx: ^Context,
	r: headless.Rect,
	p: ^Palette,
) {
	tags := [?]Tag {
		.Sidebar,
		.Canvas,
		.Border,
		.Muted,
		.Text,
		.Accent,
		.Override,
		.Confirmed,
		.Excluded,
	}
	cells := headless.strip(r, .Horizontal, len(tags), 3)
	for tag in tags {
		a := headless.take(&cells)
		push_rect(ctx, a.x, a.y, a.w, a.h, p[tag], 3)
	}
}

mode_picker :: proc(
	ctx: ^Context,
	r: headless.Rect,
	font: ^Font = nil,
) -> (
	changed, system_hovered: bool,
) {
	t := &ctx.theme
	names := [len(Mode)]string {
		r.w > 461 ? "Follow system" : "System",
		"Light",
		"Dark",
	}
	icons := [len(Mode)]Icon{.Display, .Sun, .Moon}
	i, over := button_group(
		ctx,
		r,
		names[:],
		int(t.preferences.mode),
		.Segments,
		font,
		icons = icons[:],
	)
	changed = i >= 0 && Mode(i) != t.preferences.mode
	if changed do t.preferences.mode, t.dirty = Mode(i), true
	return changed, over == int(Mode.System)
}

theme_card :: proc(
	ctx: ^Context,
	r: headless.Rect,
	font: ^Font = nil,
) -> headless.Interaction {
	t := &ctx.theme
	style := current_choice(t)
	name :=
		style.custom ? "Custom" : scheme_name(style.preset, t.light)
	if ctx.reader != nil do headless.describe(ctx, .Button, name)
	state := card(ctx, r, radius = 8)
	p := &t.palette
	label(
		ctx,
		{r.x + 16, r.y, r.w - 51, r.h / 2 + 2},
		name,
		p[.Text],
		font,
	)
	icon(
		ctx,
		.Down,
		r.x + r.w - 25,
		r.y + r.h / 4,
		state.hovered ? p[.Accent] : p[.Secondary],
		p[.Panel],
	)
	palette_strip(
		ctx,
		{r.x + 16, r.y + r.h / 2 + 3, r.w - 32, r.h / 2 - 20},
		p,
	)
	return state
}

// The filter runs only on edits. A bounded window of resolved
// palettes avoids calculating every swatch when the menu opens.
Theme_Browser :: struct {
	list:                headless.List,
	caret:               headless.Caret,
	family, found, used: int,
	light, ready, focus: bool,
	query:               [256]u8,
	rows:                [len(TINTED) + 2]i16,
	samples:             [48]struct {
		scheme:  ^Scheme,
		palette: Palette,
	},
}

@(private)
FAMILIES := [?]string{"All", "Base16", "Base24", "Tinted8"}

@(private)
filter_themes :: proc(t: ^Theme, b: ^Theme_Browser) {
	style := current_choice(t)
	b.list, b.light, b.found, b.ready = {}, t.light, 0, true
	query := string(b.query[:b.used])
	if b.family == 0 {
		if style.changed != {} &&
		   headless.matches("Custom", query) {
			b.rows[b.found] = -2
			b.found += 1
		}
		if headless.matches(scheme_name("", t.light), query) {
			b.rows[b.found] = -1
			b.found += 1
		}
	}
	for &s, i in TINTED {
		if s.light != t.light do continue
		if b.family != 0 && scheme_family(s.key) != FAMILIES[b.family] do continue
		if !headless.matches(s.name, query) && !headless.matches(s.key, query) do continue
		if !style.custom && style.preset == s.key && query == "" do b.list.scroll = max(0, (b.found - 2) * 56)
		b.rows[b.found] = i16(i)
		b.found += 1
	}
}

theme_picker :: proc(
	ctx: ^Context,
	r: headless.Rect,
	b: ^Theme_Browser,
	font: ^Font = nil,
	small: ^Font = nil,
	strong: ^Font = nil,
) -> bool {
	t := &ctx.theme
	wide := r.w >= 725
	width := wide ? r.w - 364 : r.w
	if !b.ready do b.focus = true
	_, changed := search(
		ctx,
		{r.x, r.y, width, 40},
		b.query[:],
		&b.used,
		&b.focus,
		&b.caret,
		"Search themes",
		font,
	)
	x := wide ? r.x + width + 20 : r.x
	y := wide ? r.y : r.y + 48
	chosen, _ := button_group(
		ctx,
		{x, y, r.x + r.w - x, 40},
		FAMILIES[:],
		b.family,
		.Segments,
		small,
	)
	if chosen >= 0 do b.family, changed = chosen, true
	if changed || !b.ready || b.light != t.light do filter_themes(t, b)
	top := y + 57
	separator(ctx, {r.x, top - 2, r.w, 1})
	v := rows(
		ctx,
		&b.list,
		{r.x - 8, top, r.w + 24, max(1, r.y + r.h - top)},
		b.found,
		56,
		reserve = true,
	)
	a := v.area
	headless.push_clip(ctx, a.x, a.y, a.w, a.h)
	defer headless.pop_clip(ctx)
	if b.found == 0 do label(ctx, {r.x, top, r.w, 56}, "No matching themes", t.palette[.Secondary], font)
	style := current_choice(t)
	for i in v.first ..< v.end {
		item := row_rect(&v, i)
		n := b.rows[i]
		key, name := "", ""
		family := "Built in"
		sample: ^Palette
		custom: Palette = ---
		if n == -2 {
			choice := style^
			choice.custom = true
			custom = resolve_choice(&choice, t.light)
			sample = &custom
			name, family = "Custom", "Yours"
		} else if n < 0 {
			name = scheme_name("", t.light)
			custom = t.light ? LIGHT : DARK
			sample = &custom
		} else {
			s := &TINTED[n]
			name, key, family =
				s.name, s.key, scheme_family(s.key)
			slot := &b.samples[i % len(b.samples)]
			if slot.scheme != s do slot.scheme, slot.palette = s, scheme_palette(s, s.light)
			sample = &slot.palette
		}
		on :=
			n == -2 ? style.custom : !style.custom && style.preset == key
		if ctx.reader != nil do headless.describe(ctx, .Radio, name, on)
		over, hit := headless.action_rect(
			ctx,
			item.x,
			item.y + 2,
			item.w,
			52,
		)
		highlight(
			ctx,
			item.x,
			item.y + 2,
			item.w,
			52,
			over,
			on,
			6,
		)
		p := &t.palette
		if on do circle(ctx, r.x + 4, item.y + 28, 4, p[.Accent])
		strip := min(275, r.w * 0.31)
		line := headless.Rect {
			r.x + 19,
			item.y,
			r.w - strip - 120,
			56,
		}
		if r.w < 416 do line.w += 84
		label(
			ctx,
			line,
			name,
			on ? p[.Accent] : p[.Text],
			on && strong != nil ? strong : font,
		)
		if r.w >= 416 do label(ctx, {r.x + r.w - strip - 100, item.y, 78, 56}, family, p[.Secondary], small, .Right)
		palette_strip(
			ctx,
			{r.x + r.w - strip - 3, item.y + 15, strip, 26},
			sample,
		)
		if hit {
			style.custom = n == -2
			if !style.custom do style.preset = key
			t.dirty, ctx.animating = true, true
			return true
		}
	}
	return false
}

Theme_Edit :: struct {
	light:  bool,
	draft:  Choice,
	base:   Palette,
	tag:    Tag,
	colour: Colour_Edit,
	list:   headless.List,
}

edit_theme :: proc(t: ^Theme) -> (e: Theme_Edit) {
	e.light, e.draft = t.light, current_choice(t)^
	if !e.draft.custom {
		e.draft.base = e.draft.preset
		e.draft.changed, e.draft.values = {}, {}
	}
	e.base = palette_for(e.draft.base, e.light)
	select_tag(&e, .Accent)
	return
}

@(private)
tag_value :: proc(e: ^Theme_Edit, tag: Tag) -> u32 {
	if tag in e.draft.changed do return e.draft.values[tag]
	return e.base[tag]
}

select_tag :: proc(e: ^Theme_Edit, tag: Tag) {
	e.tag, e.colour = tag, {}
	set_colour(&e.colour, tag_value(e, tag))
}

theme_tags :: proc(
	ctx: ^Context,
	r: headless.Rect,
	e: ^Theme_Edit,
	font: ^Font = nil,
) -> bool {
	v := rows(ctx, &e.list, r, len(Tag), 43, reserve = true)
	a := v.area
	headless.push_clip(ctx, a.x, a.y, a.w, a.h)
	defer headless.pop_clip(ctx)
	p := &ctx.theme.palette
	changed := false
	for i in v.first ..< v.end {
		item := row_rect(&v, i)
		tag := Tag(i)
		on := e.tag == tag
		if ctx.reader != nil do headless.describe(ctx, .Radio, TAG_NAMES[tag], on)
		over, hit := headless.action_rect(
			ctx,
			item.x,
			item.y + 2,
			item.w,
			39,
		)
		highlight(
			ctx,
			item.x,
			item.y + 2,
			item.w,
			39,
			over,
			on,
			6,
		)
		push_rect(
			ctx,
			item.x + 12,
			item.y + 10,
			23,
			23,
			tag_value(e, tag),
			5,
			1,
			p[.Border],
		)
		label(
			ctx,
			{item.x + 46, item.y, item.w - 72, 43},
			TAG_NAMES[tag],
			on ? p[.Accent] : p[.Text],
			font,
		)
		if tag in e.draft.changed do circle(ctx, item.x + item.w - 12, item.y + 21.5, 3.5, p[.Accent])
		if hit {
			select_tag(e, tag)
			ctx.animating, changed = true, true
		}
	}
	return changed
}

// Keep the editor readable even if the draft makes text
// invisible. Only the returned preview uses the edited colours.
theme_colour :: proc(
	ctx: ^Context,
	r: headless.Rect,
	e: ^Theme_Edit,
	font: ^Font = nil,
	mono: ^Font = nil,
) -> (
	preview: Palette,
	ratio: f32,
	relative: string,
) {
	if colour_picker(
		ctx,
		r,
		&e.colour,
		font,
		mono,
		&e.base[e.tag],
	) {
		if e.colour.rgb == e.base[e.tag] {
			e.draft.changed -= {e.tag}
			e.draft.values[e.tag] = 0
		} else {
			e.draft.changed += {e.tag}
			e.draft.values[e.tag] = e.colour.rgb
		}
		ctx.animating = true
	}
	preview = e.base
	for tag in e.draft.changed do preview[tag] = e.draft.values[tag]
	fg, bg := e.tag, Tag.Canvas
	if e.tag in SURFACES do fg, bg = .Text, e.tag
	if e.tag == .On_Accent do bg = .Accent
	ratio = contrast(preview[fg], preview[bg])
	relative = e.tag in SURFACES ? "Text" : TAG_NAMES[bg]
	return
}
