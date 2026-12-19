package headless

import dt "core:time/datetime"

// A cursor can cross a month without committing the date.
Calendar :: struct {
	cursor: dt.Date,
	open:   bool,
}

shift_month :: proc(cursor: ^dt.Date, months: int) {
	i := i64(cursor.month) - 1 + i64(months)
	month := i %% 12
	year := cursor.year + (i - month) / 12
	last, err := dt.last_day_of_month(year, month + 1)
	if err == .None do cursor^ = {year, i8(month + 1), min(last, cursor.day)}
}

calendar_keys :: proc(input: ^Input, cursor: ^dt.Date) -> bool {
	for key in input_keys(input) {
		step: i64
		#partial switch key {
		case .Enter, .Space:
			return true
		case .Page_Up, .Page_Down:
			shift_month(
				cursor,
				(key == .Page_Up ? -1 : 1) *
				(input.ctrl_down ? 12 : 1),
			)
		case .Home:
			cursor.day = 1
		case .End:
			cursor.day, _ = dt.last_day_of_month(
				cursor.year,
				cursor.month,
			)
		case .Left:
			step = -1
		case .Right:
			step = 1
		case .Up:
			step = -7
		case .Down:
			step = 7
		}
		if step != 0 {
			next, err := dt.add_days_to_date(cursor^, step)
			if err == .None do cursor^ = next
		}
	}
	return false
}
