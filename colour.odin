package skjar

import "core:strconv"
import "headless"

Colour_Edit :: struct {
	rgb:             u32,
	hex:             [6]u8,
	used:            int,
	typing, replace: bool,
	drag:            int,
}

set_colour :: proc(e: ^Colour_Edit, rgb: u32) {
	e.rgb, e.used = rgb & 0xffffff, 6
	digits := "0123456789ABCDEF"
	for &c, i in e.hex do c = digits[(rgb >> uint(20 - i * 4)) & 15]
}

@(private)
colour_keys :: proc(e: ^Colour_Edit, input: ^headless.Input) {
	if text, ok := headless.take_replacement(input, e, &e.hex, .Text, hex = true); ok {
		e.used, e.replace = 0, false
		colour_digits(e, text)
	}
	for key in headless.input_keys(input) {
		#partial switch key {
		case .Escape:
			set_colour(e, e.rgb)
			e.typing, e.replace = false, false
			return
		case .Enter:
			if e.used == 6 do e.typing = false
		case .A:
			if input.ctrl_down do e.replace = true
		case .Backspace, .Delete:
			e.used = e.replace ? 0 : max(0, e.used - 1)
			e.replace = false
		}
	}
	if !e.typing || input.ctrl_down do return
	colour_digits(e, headless.input_text(input))
}

@(private)
colour_digits :: proc(e: ^Colour_Edit, text: string) {
	for c in transmute([]u8)text {
		d := c >= 'a' && c <= 'f' ? c - 32 : c
		if !(d >= '0' && d <= '9' || d >= 'A' && d <= 'F') do continue
		if e.replace do e.used, e.replace = 0, false
		if e.used == 6 do break
		e.hex[e.used] = d
		e.used += 1
		if e.used == 6 {
			value, ok := strconv.parse_uint(
				string(e.hex[:]),
				16,
			)
			if ok do e.rgb = u32(value)
		}
	}
}

// RGB tracks share the same value as the hexadecimal editor.
// Partial input stays local until all six digits are valid.
colour_picker :: proc(
	ctx: ^Context,
	r: headless.Rect,
	e: ^Colour_Edit,
	font: ^Font = nil,
	mono: ^Font = nil,
	reset: ^u32 = nil,
) -> (
	changed: bool,
) {
	if r.w < 1 || r.h < 1 do return false
	p := &ctx.theme.palette
	previous := e.rgb
	if !e.typing && e.used != 6 do set_colour(e, e.rgb)
	field := min(r.w, 136)
	x, y := r.x + r.w - field, r.y
	if ctx.reader != nil do headless.describe(ctx, .Field, "Hex colour")
	over, hit := headless.action_rect(ctx, x, y, field, 42)
	if ctx.reader != nil {
		headless.read_editor(ctx, e, &e.hex, .Text, len(e.hex), hex = true)
	}
	if hit do e.typing, e.replace = true, true
	else if ctx.input.mouse_pressed && e.used == 6 do e.typing = false
	if e.typing do colour_keys(e, ctx.input)
	if ctx.reader != nil do headless.read_edit(ctx, string(e.hex[:e.used]), e.used, e.used, e.typing)
	headless.direction_field(
		ctx,
		string(e.hex[:e.used]),
		e.used,
		e.typing,
		hit,
	)
	if reset != nil &&
	   button(
		   ctx,
		   x,
		   y + 46,
		   field,
		   30,
		   "Reset colour",
		   font = font,
		   quiet = true,
		   enabled = e.rgb != reset^ || e.used != 6,
	   ) {
		set_colour(e, reset^)
		e.typing, e.replace = false, false
	}
	pitch := max(0, (r.h - 95) / 3)
	span := max(0, r.w - 123)
	for name, i in ([?]string{"Red", "Green", "Blue"}) {
		shift := uint(16 - 8 * i)
		other := e.rgb & ~(u32(255) << shift)
		n := (e.rgb >> shift) & 255
		a, mid := r.x + 69, y + 95 + pitch * f32(i) + 16
		grabbed := e.drag == i + 1
		bar := headless.Rect{a - 9, mid - 18, span + 18, 36}
		d := headless.drag(ctx, bar, &grabbed)
		if step := headless.direction_adjust(
			ctx,
			bar,
			.Horizontal,
		); step != 0 {
			e.typing, e.replace = false, false
			n = u32(clamp(int(n) + step, 0, 255))
			set_colour(e, other | (n << shift))
		}
		if d.active && span > 0 {
			e.drag, e.typing = grabbed ? i + 1 : 0, false
			n = u32(clamp((d.x - a) / span, 0, 1) * 255 + 0.5)
			set_colour(e, other | (n << shift))
		}
		label(
			ctx,
			{r.x, mid - 16, 63, 32},
			name,
			p[.Text],
			font,
		)
		gradient(
			ctx,
			{a, mid - 5, span, 10},
			other,
			other | (255 << shift),
		)
		circle(
			ctx,
			a + f32(n) / 255 * span,
			mid,
			9,
			e.rgb,
			2,
			d.over || grabbed ? p[.Accent] : p[.Text],
		)
		buf: [4]u8 = ---
		digits := strconv.write_int(buf[:], i64(n), 10)
		label(
			ctx,
			{a + span + 8, mid - 16, 46, 32},
			digits,
			p[.Secondary],
			mono,
			.Right,
		)
	}
	if over do headless.set_cursor(&ctx.frame, .Text)
	if x > r.x + 12 do push_rect(ctx, r.x, y, x - r.x - 12, 68, e.rgb, 7, 1, p[.Border])
	push_rect(
		ctx,
		x,
		y,
		field,
		42,
		p[.Chip],
		6,
		1,
		focus_border(ctx, x, y, over, e.typing),
	)
	buf: [7]u8 = ---
	buf[0] = '#'
	copy(buf[1:], e.hex[:e.used])
	text := string(buf[:1 + e.used])
	start :=
		x +
		max(3, (field - text_width(ctx, "#000000", mono)) / 2)
	if e.typing && e.replace do push_rect(ctx, start + text_width(ctx, "#", mono) - 1, y + 9, text_width(ctx, "000000", mono) + 2, 24, p[.Selection], 3)
	label(
		ctx,
		{start, y, max(0, x + field - start), 42},
		text,
		p[.Text],
		mono,
	)
	if e.typing && !e.replace do push_rect(ctx, start + 1 + text_width(ctx, text, mono), y + 12, 1, 18, p[.Accent])
	return previous != e.rgb
}
