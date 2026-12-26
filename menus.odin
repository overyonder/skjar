package skjar

import "headless"

// Use the row directly for a changing list of commands. A note
// can be a shortcut, a count or a reason a command is unavailable.
Menu_Mark :: enum {
	None,
	Space,
	Box,
	Checked,
}

menu_item :: proc(
	ctx: ^Context,
	r: headless.Rect,
	title: string,
	font: ^Font = nil,
	selected := false,
	enabled := true,
	mark: Menu_Mark = .None,
	note := "",
	small: ^Font = nil,
	more := false,
	id: u64 = 0,
	hint: ^string = nil,
) -> (
	state: headless.Interaction,
) {
	p := &ctx.theme.palette
	if ctx.reader != nil {
		if mark == .Checked || mark == .Box {
			headless.describe(ctx, .Check, title, mark == .Checked, note)
		} else do headless.describe(ctx, .Button, title, selected, note)
	}
	state = headless.pressable(
		ctx,
		r.x,
		r.y,
		r.w,
		r.h,
		id,
		enabled,
	)
	state.pressed &= enabled
	hot := enabled && (state.hovered || state.focused)
	highlight(ctx, r.x, r.y, r.w, r.h, hot, selected, 5, id)
	text := headless.inset(r, 13, 0)
	if mark != .None {
		if mark != .Space {
			checkbox_mark(
				ctx, r.x + 8, r.y + (r.h - 15) / 2,
				15, mark == .Checked,
			)
		}
		text.x, text.w = text.x + 22, text.w - 22
	}
	if more {
		text.w -= 21
		chevron(
			ctx,
			r.x + r.w - 19,
			r.y + (r.h - 8) / 2,
			p[.Secondary],
		)
	}
	if note != "" {
		face := small != nil ? small : font
		width := min(text.w * 0.56, text_width(ctx, note, face))
		label(
			ctx,
			{text.x + text.w - width, r.y, width, r.h},
			note,
			p[.Muted],
			face,
			.Right,
		)
		text.w -= width + 10
	}
	ink :=
		!enabled ? p[.Secondary] : selected ? p[.Accent] : p[.Text]
	if label(ctx, text, title, ink, font) && state.hovered && hint != nil do hint^ = title
	return
}

Menu_Item :: struct {
	title, shortcut: string,
	id:              int,
	mark:            Menu_Mark,
	disabled:        bool,
	children:        []Menu_Item,
}

Menu :: struct {
	anchor:      headless.Rect,
	root, depth: int,
	levels:      [8]headless.List,
	bounds:      [8]headless.Rect,
	last:        [2]f32,
}

open_menu :: proc(s: ^Menu, anchor: headless.Rect, root := 0) {
	s.anchor, s.root, s.depth = anchor, root, 1
	s.levels[0] = {
		selected = -1,
	}
	s.last = {-1, -1}
}

@(private)
menu_keys :: proc(
	ctx: ^Context,
	list: ^headless.List,
	items: []Menu_Item,
	height: f32,
) -> (
	enter, right: bool,
) {
	n := len(items)
	for key in headless.input_keys(ctx.input) {
		if key == .Enter || key == .Space do enter = true
		if key == .Right do right = true
		if !headless.move(list, key, n, 34, height) do continue
		list.motion = {}
		back := key == .Up || key == .End || key == .Page_Up
		for tried := 0;
		    tried < n && items[list.selected].disabled;
		    tried += 1 {
			next := (list.selected + (back ? n - 1 : 1)) % n
			list.selected = next
			list.scroll = clamp(
				list.scroll,
				min(next * 34, (next + 1) * 34 - int(height)),
				next * 34,
			)
		}
	}
	return
}

// Only descend the open branch. Draw after the background. A
// keyboard or pointer selection returns the leaf's caller-defined ID.
menu :: proc(
	ctx: ^Context,
	s: ^Menu,
	items: []Menu_Item,
	font: ^Font = nil,
	width: f32 = 246,
	small: ^Font = nil,
) -> (
	id: int,
	picked: bool,
) {
	if s.depth == 0 do return
	i := ctx.input
	back :=
		headless.pressed(i, .Escape) ||
		(s.depth > 1 && headless.pressed(i, .Left))
	if back {
		s.depth -= 1
		ctx.animating = true
		if s.depth == 0 do return
	}
	anchor := s.anchor
	choices := items
	outside :=
		i.mouse_pressed &&
		!headless.contains(anchor, i.press_x, i.press_y)
	moved := s.last.x != i.mouse_x || s.last.y != i.mouse_y
	s.last = {i.mouse_x, i.mouse_y}
	// Deep menus may overlap a parent when the window is narrow.
	// Route the event to the top surface visible at the press.
	top := 0
	x, y :=
		i.mouse_pressed ? i.press_x : i.mouse_x,
		i.mouse_pressed ? i.press_y : i.mouse_y
	for j := s.depth - 1; j > 0; j -= 1 {
		if headless.contains(s.bounds[j], x, y) {
			top = j
			break
		}
	}
	opened := s.depth
	for level := 0; level < s.depth; level += 1 {
		if len(choices) == 0 {
			s.depth = level
			break
		}
		r := headless.popup_rect(
			ctx,
			anchor,
			width,
			12 + 34 * f32(len(choices)),
			level > 0,
		)
		if r.h <= 12 {
			s.depth = level
			break
		}
		s.bounds[level] = r
		shield: headless.Shield
		blocked := level < top || level >= opened
		if blocked do headless.block_input(ctx, &shield)
		outside &= !headless.contains(r, i.press_x, i.press_y)
		popover(ctx, r)
		list := &s.levels[level]
		list.selected = clamp(
			list.selected,
			-1,
			len(choices) - 1,
		)
		body := headless.inset(r, 6, 6)
		enter, right := false, false
		if level + 1 == s.depth && !back do enter, right = menu_keys(ctx, list, choices, body.h)
		v := rows(ctx, list, body, len(choices), 34)
		headless.push_clip(ctx, body.x, body.y, body.w, body.h)
		next := -1
		for j in v.first ..< v.end {
			item := &choices[j]
			cell := row_rect(&v, j)
			more := len(item.children) > 0
			enabled :=
				!item.disabled &&
				(!more || level + 1 < len(s.levels))
			a := menu_item(
				ctx,
				cell,
				item.title,
				font,
				j == list.selected,
				enabled,
				item.mark,
				item.shortcut,
				small,
				more,
			)
			if !enabled do continue
			choose :=
				a.pressed ||
				(enter || right && more) && j == list.selected
			if choose && !more {
				id, picked, s.depth = item.id, true, 0
				ctx.animating = true
				break
			}
			if choose || moved && a.hovered && !back {
				if j != list.selected || choose {
					list.selected = j
					s.depth = level + 1
					if more {
						child := &s.levels[s.depth]
						child^ = {
							selected = -1,
						}
						if choose do menu_keys_first(child, item.children)
						s.depth += 1
					}
					ctx.animating = true
				}
			}
			if j == list.selected && more && level + 1 < s.depth do next = j
		}
		headless.pop_clip(ctx)
		if blocked do headless.restore_input(ctx, &shield)
		if picked do return
		if next < 0 || next != list.selected {
			s.depth = level + 1
			break
		}
		anchor = row_rect(&v, next)
		anchor.x, anchor.w = r.x, r.w
		choices = choices[next].children
		back = back || enter || right
	}
	if outside {
		s.depth = 0
		ctx.animating = true
	}
	return
}

@(private)
menu_keys_first :: proc(
	list: ^headless.List,
	items: []Menu_Item,
) {
	for item, i in items {
		if !item.disabled {
			list.selected = i
			list.scroll = i * 34
			return
		}
	}
}

// Use a zero-size anchor for context menus at the pointer.
context_menu :: proc(
	ctx: ^Context,
	s: ^Menu,
	r: headless.Rect,
	items: []Menu_Item,
	font: ^Font = nil,
	width: f32 = 246,
) -> (
	id: int,
	picked: bool,
) {
	i := ctx.input
	if i.context_pressed &&
	   headless.contains(r, i.context_x, i.context_y) &&
	   headless.contains(
		   ctx.clips[headless.current_clip_idx(ctx)],
		   i.context_x,
		   i.context_y,
	   ) {
		open_menu(s, {i.context_x, i.context_y, 0, 0})
	}
	return menu(ctx, s, items, font, width)
}

dropdown_menu :: proc(
	ctx: ^Context,
	s: ^Menu,
	r: headless.Rect,
	title: string,
	items: []Menu_Item,
	font: ^Font = nil,
	width: f32 = 246,
) -> (
	id: int,
	picked: bool,
) {
	if select_button(ctx, r, title, font).pressed {
		if s.depth != 0 {
			s.depth = 0
			return
		}
		open_menu(s, r)
	}
	s.anchor = r
	return menu(ctx, s, items, font, width)
}

menu_bar :: proc(
	ctx: ^Context,
	s: ^Menu,
	r: headless.Rect,
	items: []Menu_Item,
	font: ^Font = nil,
	width: f32 = 246,
) -> (
	id: int,
	picked: bool,
) {
	panel(ctx, r, .Panel, .Bottom)
	if s.root < 0 || s.root >= len(items) do s.depth = 0
	x := r.x + 4
	for &item, index in items {
		w := min(
			r.x + r.w - x,
			text_width(ctx, item.title, font) + 24,
		)
		if w <= 0 do break
		cell := headless.Rect{x, r.y + 3, w, r.h - 6}
		on := s.depth > 0 && s.root == index
		if ctx.reader != nil do headless.describe(ctx, .Button, item.title, on)
		a := headless.pressable(
			ctx,
			cell.x,
			cell.y,
			cell.w,
			cell.h,
			enabled = !item.disabled,
		)
		over, hit := a.hovered, a.pressed && !item.disabled
		highlight(
			ctx,
			cell.x,
			cell.y,
			cell.w,
			cell.h,
			over && !item.disabled,
			on,
		)
		p := &ctx.theme.palette
		label(
			ctx,
			cell,
			item.title,
			item.disabled ? p[.Muted] : p[.Text],
			font,
			.Center,
		)
		if on do s.anchor = cell
		if hit && on do s.depth = 0
		else if hit || !on && !item.disabled && over && s.depth > 0 {
			if len(item.children) > 0 do open_menu(s, cell, index)
			else if hit {
				s.depth = 0
				return item.id, true
			}
		}
		x += w
	}
	if s.depth == 0 do return
	return menu(ctx, s, items[s.root].children, font, width)
}
