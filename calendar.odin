package skjar

import "core:strconv"
import dt "core:time/datetime"
import "headless"
import "platform"

// Place the days in seven columns from one weekday calculation.
// Page Up and Down change months, Ctrl changes years.
calendar :: proc(
	ctx: ^Context,
	r: headless.Rect,
	state: ^headless.Calendar,
	date: ^dt.Date,
	font: ^Font = nil,
	keys := true,
	first: dt.Weekday = .Monday,
) -> bool {
	if r.w <= 0 || r.h <= 0 do return false
	cursor := &state.cursor
	if dt.validate_date(cursor^) != .None {
		cursor^ =
			dt.validate_date(date^) == .None ? date^ : dt.Date{2000, 1, 1}
	}
	commit := keys && headless.calendar_keys(ctx.input, cursor)
	months := [?]string {
		"January",
		"February",
		"March",
		"April",
		"May",
		"June",
		"July",
		"August",
		"September",
		"October",
		"November",
		"December",
	}
	days := [?]string{"Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"}
	title: [48]u8 = ---
	text := platform.write_text(title[:], months[cursor.month - 1], " ", int(cursor.year))
	h := min(36, r.h / 8)
	at := pagination(ctx, {r.x, r.y, r.w, h}, 0, 1, text, font)
	if at >= 0 do headless.shift_month(cursor, (2 * at - 1) * (ctx.input.ctrl_down ? 12 : 1))
	first_day, _ := dt.components_to_ordinal(
		cursor.year,
		cursor.month,
		1,
	)
	offset :=
		(int(dt.day_of_week(first_day)) - int(first) + 7) % 7
	last, _ := dt.last_day_of_month(cursor.year, cursor.month)
	p := &ctx.theme.palette
	for i in 0 ..< 7 {
		cell := headless.cell(r.x, r.y + h, r.w, h, 7, i, 0)
		label(
			ctx,
			cell,
			days[(int(first) + i) % 7],
			p[.Muted],
			font,
			.Center,
		)
	}
	top := r.y + 2 * h
	weeks := (offset + int(last) + 6) / 7
	height := (r.h - 2 * h) / f32(weeks)
	current :=
		date.year == cursor.year && date.month == cursor.month
	for day in 1 ..= int(last) {
		area := headless.cell(
			r.x,
			top,
			r.w,
			height,
			7,
			offset + day - 1,
			0,
		)
		selected := current && int(date.day) == day
		focused := int(cursor.day) == day
		buf: [2]u8 = ---
		digits := strconv.write_int(buf[:], i64(day), 10)
		if ctx.reader != nil do headless.describe(ctx, .Radio, digits, selected)
		action := headless.pressable(
			ctx,
			area.x,
			area.y,
			area.w,
			area.h,
		)
		if action.pressed {
			cursor.day = i8(day)
			commit = true
		}
		if selected || focused || action.hovered {
			tint :=
				selected ? p[.Accent] : action.hovered ? p[.Hover] : p[.Chip]
			push_rect(
				ctx,
				area.x + 1,
				area.y + 1,
				area.w - 2,
				area.h - 2,
				tint,
				5,
				focused ? 1 : 0,
				p[.Accent],
			)
		}
		label(
			ctx,
			area,
			digits,
			selected ? p[.On_Accent] : p[.Text],
			font,
			.Center,
		)
	}
	if commit do date^ = cursor^
	return commit
}

// Draw after the content below the popup, as with select_box.
date_picker :: proc(
	ctx: ^Context,
	r: headless.Rect,
	state: ^headless.Calendar,
	date: ^dt.Date,
	font: ^Font = nil,
	id: u64 = 0,
) -> bool {
	buf: [32]u8 = ---
	value :=
		dt.validate_date(date^) == .None ? write_date(buf[:], date^) : "Choose date"
	trigger := select_button(
		ctx,
		r,
		value,
		font,
		id,
		on = state.open,
	)
	if trigger.pressed {
		state.open = !state.open
		state.cursor = date^
	}
	if !state.open do return false
	bounds := headless.popup_rect(ctx, r, max(290, r.w), 304)
	if popover(ctx, bounds) && !trigger.pressed {
		state.open = false
		ctx.animating = true
		return false
	}
	if calendar(
		ctx,
		headless.inset(bounds, 8, 8),
		state,
		date,
		font,
		!trigger.pressed,
	) {
		state.open = false
		ctx.animating = true
		return true
	}
	return false
}

time_picker :: proc(
	ctx: ^Context,
	r: headless.Rect,
	value: ^dt.Time,
	font: ^Font = nil,
	seconds := false,
) -> bool {
	count := seconds ? 3 : 2
	cells := headless.strip(r, .Horizontal, count, gap = 16)
	parts := [3]^i8{&value.hour, &value.minute, &value.second}
	changed := false
	for part, i in parts[:count] {
		n := int(part^)
		buf := [2]u8{u8('0' + n / 10), u8('0' + n % 10)}
		area := headless.take(&cells)
		delta, _, _ := stepper(ctx, area, string(buf[:]), font)
		if delta != 0 {
			part^ = i8((n + delta) %% (i == 0 ? 24 : 60))
			changed = true
		}
		if i + 1 < count do label(ctx, {area.x + area.w, area.y, 16, area.h}, ":", ctx.theme.palette[.Muted], font, .Center)
	}
	return changed
}

// As 2026-12-24
@(private)
write_date :: proc(buf: []u8, date: dt.Date) -> string {
	put :: proc(buf: []u8, value: int) {
		rest := value
		#reverse for &c in buf {
			c = u8(rest % 10) + '0'
			rest /= 10
		}
	}
	put(buf[:4], int(date.year))
	put(buf[5:7], int(date.month))
	put(buf[8:10], int(date.day))
	buf[4], buf[7] = '-', '-'
	return string(buf[:10])
}
