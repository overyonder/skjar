package skjar

import "core:math"

Tag     :: enum u8 {
	Canvas,
	Sidebar,
	Panel,
	Border,
	Divider,
	Outline,
	Alternate,
	Hover,
	Selection,
	Field,
	Chip,
	Chip_Hover,
	Accent,
	Accent_Hover,
	Accent_Tint,
	On_Accent,
	Text,
	Secondary,
	Muted,
	Confirmed,
	Confirmed_Tint,
	Override,
	Override_Tint,
	Excluded,
	Excluded_Tint,
	Scroll_Thumb,
	Scroll_Hover,
	Scroll_Track,
}
Palette :: [Tag]u32

DARK :: Palette {
	.Canvas         = 0x191817,
	.Sidebar        = 0x0A0908,
	.Panel          = 0x181512,
	.Border         = 0x42382F,
	.Divider        = 0x2C2621,
	.Outline        = 0x756453,
	.Alternate      = 0x141210,
	.Hover          = 0x2B241E,
	.Selection      = 0x3A2514,
	.Field          = 0x0D0B0A,
	.Chip           = 0x211D19,
	.Chip_Hover     = 0x302720,
	.Accent         = 0xFF9000,
	.Accent_Hover   = 0xFFB052,
	.Accent_Tint    = 0x392310,
	.On_Accent      = 0x190E04,
	.Text           = 0xFFF5E8,
	.Secondary      = 0xC5B7A9,
	.Muted          = 0xAC9D8C,
	.Confirmed      = 0x64E6C0,
	.Confirmed_Tint = 0x102D26,
	.Override       = 0xFFDB71,
	.Override_Tint  = 0x332918,
	.Excluded       = 0xFF8474,
	.Excluded_Tint  = 0x351C19,
	.Scroll_Thumb   = 0x82705E,
	.Scroll_Hover   = 0xC5A986,
	.Scroll_Track   = 0x141210,
}

LIGHT :: Palette {
	.Canvas         = 0xFFF6E5,
	.Sidebar        = 0xF6EDE1,
	.Panel          = 0xFBF3E9,
	.Border         = 0xCDBBA6,
	.Divider        = 0xE5D9CA,
	.Outline        = 0x876D53,
	.Alternate      = 0xFBF5EC,
	.Hover          = 0xF2E4D3,
	.Selection      = 0xFCE1C5,
	.Field          = 0xFFFDF9,
	.Chip           = 0xF4EBDD,
	.Chip_Hover     = 0xECDCC8,
	.Accent         = 0x9E4200,
	.Accent_Hover   = 0x803300,
	.Accent_Tint    = 0xFFE3C6,
	.On_Accent      = 0xFFFFFF,
	.Text           = 0x281B11,
	.Secondary      = 0x574637,
	.Muted          = 0x6A5644,
	.Confirmed      = 0x006450,
	.Confirmed_Tint = 0xD9F3E9,
	.Override       = 0x7C5200,
	.Override_Tint  = 0xF8ECCC,
	.Excluded       = 0xB02C21,
	.Excluded_Tint  = 0xFCE3DF,
	.Scroll_Thumb   = 0x9A8269,
	.Scroll_Hover   = 0x674E36,
	.Scroll_Track   = 0xEFE5D8,
}

Mode :: enum u8 {
	System,
	Light,
	Dark,
}

Choice :: struct {
	preset:  string,
	custom:  bool,
	base:    string,
	changed: bit_set[Tag],
	values:  Palette,
}

Preferences :: struct {
	mode:        Mode,
	light, dark: Choice,
}

Theme :: struct {
	preferences:  Preferences,
	light, dirty: bool,
	revision:     u32,
	palette:      Palette,
	clear:        [4]f32,
}

current_choice :: proc(t: ^Theme) -> ^Choice {
	return t.light ? &t.preferences.light : &t.preferences.dark
}

scheme_for :: proc(key: string, light: bool) -> ^Scheme {
	if key != "" {
		for &s in TINTED {
			if s.light == light && s.key == key do return &s
		}
	}
	return nil
}

mix_colour :: #force_inline proc(
	a, b: u32,
	amount: f32,
) -> u32 {
	if amount <= 0 do return a & 0xffffff
	if amount >= 1 do return b & 0xffffff
	t := u32(amount * 256 + 0.5)
	rb :=
		((a & 0xff00ff) * (256 - t) +
			(b & 0xff00ff) * t +
			0x800080) >>
		8
	g :=
		((a & 0xff00) * (256 - t) +
			(b & 0xff00) * t +
			0x8000) >>
		8
	return (rb & 0xff00ff) | (g & 0xff00)
}

linear_channel :: proc(n: u32) -> f32 {
	c := f32(n & 255) / 255
	return(
		c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4) \
	)
}

luminance :: proc(rgb: u32) -> f32 {
	return(
		0.2126 * linear_channel(rgb >> 16) +
		0.7152 * linear_channel(rgb >> 8) +
		0.0722 * linear_channel(rgb) \
	)
}

contrast :: proc(a, b: u32) -> f32 {
	x, y := luminance(a), luminance(b)
	return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

// Mix only as far as needed on the least contrasting surface. This
// runs on a theme change, never on text emission. Custom RGBs are exact.
legible :: proc(value, surface, ink: u32, minimum: f32) -> u32 {
	if contrast(value, surface) >= minimum do return value
	lo, hi := 0, 256
	for hi - lo > 1 {
		m := (hi + lo) / 2
		if contrast(mix_colour(value, ink, f32(m) / 256), surface) < minimum do lo = m
		else do hi = m
	}
	return mix_colour(value, ink, f32(hi) / 256)
}

palette_for :: proc(key: string, light: bool) -> (p: Palette) {
	s := scheme_for(key, light)
	return scheme_palette(s, light)
}

@(private)
scheme_palette :: proc(
	s: ^Scheme,
	light: bool,
) -> (
	p: Palette,
) {
	if s == nil do return light ? LIGHT : DARK
	bg := s.background
	white, black :: u32(0xffffff), u32(0)
	ink: u32 = luminance(bg) > 0.179 ? black : white
	paper := ink == black ? white : black
	// Some bases are mid-grey. Keep their hue and leave room for
	// distinct selected rows, chips and hover states.
	bg = legible(bg, ink, paper, 7)
	p[.Canvas] = bg
	p[.Sidebar] = mix_colour(bg, paper, 0.25)
	p[.Field] = mix_colour(bg, paper, 0.11)
	p[.Panel] = mix_colour(bg, s.surface, 0.44)
	p[.Alternate] = mix_colour(bg, s.surface, 0.23)
	p[.Chip] = mix_colour(bg, s.surface, 0.76)
	p[.Chip_Hover] = mix_colour(bg, s.edge, 0.62)
	p[.Hover] = mix_colour(bg, s.edge, 0.47)
	p[.Accent_Tint] = mix_colour(bg, s.accent, 0.14)
	p[.Selection] = mix_colour(bg, s.accent, 0.19)
	p[.Confirmed_Tint] = mix_colour(bg, s.positive, 0.12)
	p[.Excluded_Tint] = mix_colour(bg, s.negative, 0.12)
	p[.Override_Tint] = mix_colour(bg, s.warning, 0.12)
	p[.Scroll_Track] = mix_colour(bg, s.edge, 0.24)
	worst := bg
	for tag in SURFACES {
		p[tag] = legible(p[tag], ink, paper, 7)
		if contrast(p[tag], ink) < contrast(worst, ink) do worst = p[tag]
	}
	p[.Text] = legible(s.foreground, worst, ink, 5.5)
	p[.Secondary] = legible(s.dim, worst, ink, 4.9)
	p[.Muted] = legible(
		mix_colour(s.dim, bg, 0.1),
		worst,
		ink,
		4.5,
	)
	p[.Accent] = legible(s.accent, worst, ink, 4.5)
	p[.Accent_Hover] = mix_colour(p[.Accent], ink, 0.18)
	p[.On_Accent] = legible(bg, p[.Accent], paper, 4.5)
	p[.Confirmed] = legible(s.positive, worst, ink, 4.5)
	p[.Override] = legible(s.warning, worst, ink, 4.5)
	p[.Excluded] = legible(s.negative, worst, ink, 4.5)
	p[.Outline] = legible(s.edge, worst, ink, 3)
	p[.Border] = mix_colour(bg, p[.Outline], 0.54)
	p[.Divider] = mix_colour(bg, p[.Outline], 0.30)
	p[.Scroll_Thumb] = p[.Outline]
	p[.Scroll_Hover] = p[.Secondary]
	return
}

SURFACES :: bit_set[Tag] {
	.Canvas,
	.Sidebar,
	.Panel,
	.Alternate,
	.Hover,
	.Selection,
	.Field,
	.Chip,
	.Chip_Hover,
	.Accent_Tint,
	.Confirmed_Tint,
	.Override_Tint,
	.Excluded_Tint,
}

resolve_choice :: proc(
	style: ^Choice,
	light: bool,
) -> (
	p: Palette,
) {
	p = palette_for(
		style.custom ? style.base : style.preset,
		light,
	)
	if style.custom {
		for tag in style.changed do p[tag] = style.values[tag]
	}
	return
}

set_palette :: proc(t: ^Theme, desktop_light: bool) {
	mode := t.preferences.mode
	light := mode == .Light || mode == .System && desktop_light
	if !t.dirty && t.light == light do return
	t.light, t.dirty = light, false
	t.revision += 1
	p := resolve_choice(current_choice(t), light)
	t.palette = p
	t.clear = {
		linear_channel(p[.Canvas] >> 16),
		linear_channel(p[.Canvas] >> 8),
		linear_channel(p[.Canvas]),
		1,
	}
}

// Select a preset for the next frame. Empty keys select the
// corresponding built-in palette. Unknown keys leave the
// current selection intact.
use_preset :: proc(
	t: ^Theme,
	key: string,
	light: bool,
) -> bool {
	style := light ? &t.preferences.light : &t.preferences.dark
	mode: Mode = light ? .Light : .Dark
	if t.preferences.mode == mode &&
	   !style.custom &&
	   style.preset == key {
		return true
	}
	if key != "" {
		scheme := scheme_for(key, light)
		if scheme == nil do return false
		style.preset = scheme.key
	} else {
		style.preset = ""
	}
	style.custom = false
	t.preferences.mode = mode
	t.dirty = true
	return true
}
