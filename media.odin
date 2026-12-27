package skjar

import "core:math"
import "core:strconv"
import "headless"
import "platform"

// A player presents decoded frames and reports actions. The
// stream, playback clock and decoder stay with the application.
Playback :: struct {
	elapsed, duration:              f64,
	chapter, chapters:              int,
	volume:                         int,
	paused, ended, muted, captions: bool,
	has_audio, has_captions:        bool,
}

Transport :: struct {
	seeking, adjusting: bool,
}

// Nonzero IDs opt individual controls into the surrounding form's Tab order.
Transport_Keys :: struct {
	play, seek, mute, volume: u64,
}

timecode :: proc(buf: []u8, seconds: f64) -> string {
	n := max(0, int(seconds))
	if len(buf) < 24 do return ""
	digits := strconv.write_int(
		buf,
		i64(n >= 3600 ? n / 3600 : n / 60),
		10,
	)
	at := len(digits)
	if n >= 3600 {
		buf[at], buf[at + 1], buf[at + 2] =
			':', u8(n / 600 % 6) + '0', u8(n / 60 % 10) + '0'
		at += 3
	}
	buf[at], buf[at + 1], buf[at + 2] =
		':', u8(n / 10 % 6) + '0', u8(n % 10) + '0'
	return string(buf[:at + 3])
}

// A screen reader can interpret 49:02 as 49 hours and two minutes.
@(private = "file")
spoken_duration :: proc(buf: []u8, seconds: f64) -> string {
	n := max(0, int(seconds))
	h, m, s := n / 3600, n / 60 % 60, n % 60
	at := 0
	if h > 0 do at = len(platform.write_text(buf, h, h == 1 ? " hour " : " hours "))
	if m > 0 do at += len(platform.write_text(buf[at:], m, m == 1 ? " minute " : " minutes "))
	at += len(platform.write_text(buf[at:], s, s == 1 ? " second" : " seconds"))
	return string(buf[:at])
}

// Pass a poster as the frame while paused before the first play.
video_frame :: proc(
	ctx: ^Context,
	r: headless.Rect,
	frame: Glyph,
	poster := false,
	opacity := u8(255),
	font: ^Font = nil,
) -> bool {
	push_rect(ctx, r.x, r.y, r.w, r.h, 0)
	if frame.w > 0 {
		fit_image(
			ctx,
			frame,
			r.x,
			r.y,
			r.w,
			r.h,
			opacity = opacity,
		)
	} else {
		label(
			ctx,
			r,
			"Opening video…",
			0xdddddd,
			font,
			.Center,
		)
	}
	if !poster do return false
	a := headless.centered(r, 102, 42)
	return button(
		ctx,
		a.x,
		a.y,
		a.w,
		a.h,
		"Play video",
		primary = true,
		font = font,
	)
}

audio_cover :: proc(
	ctx: ^Context,
	r: headless.Rect,
	art: Glyph,
	title, subtitle: string,
	font: ^Font = nil,
	small: ^Font = nil,
	opacity := u8(255),
) {
	side := min(368, r.h - 102, r.w - 30)
	if side >= 32 && art.w > 0 {
		fit_image(
			ctx,
			art,
			r.x + (r.w - side) / 2,
			r.y + (r.h - side) / 2 - 33,
			side,
			side,
			opacity = opacity,
		)
	} else {
		side = 0
	}
	y := r.y + (r.h + side) / 2
	label(
		ctx,
		{r.x + 10, y - 12, r.w - 20, 32},
		title,
		ctx.theme.palette[.Text],
		font,
		.Center,
	)
	if r.h >= 100 do label(ctx, {r.x + 10, y + 20, r.w - 20, 32}, subtitle, ctx.theme.palette[.Secondary], small, .Center)
}

// The same controls work under a video, an album cover or on
// their own. A nonnegative preview is a pointer time in seconds.
transport :: proc(
	ctx: ^Context,
	r: headless.Rect,
	t: ^Transport,
	s: ^Playback,
	font: ^Font = nil,
	mono: ^Font = nil,
	small: ^Font = nil,
	ids: Transport_Keys = {},
) -> (
	seek: bool,
	preview: f64,
) {
	preview = -1
	p := &ctx.theme.palette
	area := headless.inset(r, 13, 0)
	left, w := area.x, area.w
	if w <= 0 do return
	bar := headless.Rect{left, r.y + 10, w, 22}
	// On a narrow form the clock fits beside the seek bar, leaving
	// the lower row for the same controls as a full-width player.
	compact := s.has_audio && ids.volume != 0 && w < 411
	if compact do bar.w = max(w-124, w*0.48)
	fraction := s.duration > 0 ? f32(s.elapsed / s.duration) : 0
	if ctx.reader != nil {
		headless.describe(ctx, .Slider, "Playback position")
	}
	seconds := min(5, s.duration * 0.05)
	steps: int
	dragged, hover := slider(
		ctx,
		bar,
		&fraction,
		&t.seeking,
		quiet = true,
		step = s.duration > 0 ? f32(seconds / s.duration) : 0,
		id = ids.seek,
		steps = &steps,
	)
	if s.duration > 0 {
		if dragged {
			seek = true
			if steps != 0 {
				at := s.elapsed + f64(steps) * seconds
				s.elapsed = clamp(at, 0, s.duration)
			} else do s.elapsed = f64(fraction) * s.duration
			if s.elapsed < s.duration do s.ended = false
		}
		if hover do preview = f64(headless.fraction(bar, .Horizontal, ctx.input.mouse_x, ctx.input.mouse_y)) * s.duration
	}
	if ctx.reader != nil {
		clock: [64]u8 = ---
		headless.read_level_text(ctx, spoken_duration(clock[:], s.elapsed))
	}
	y := r.y + 38
	title := s.ended ? "Replay" : s.paused ? "Play" : "Pause"
	if button(
		   ctx,
		   left,
		   y,
		   compact ? min(w*0.36, 80) : min(w, 86),
		   36,
		   title,
		   primary = true,
		   font = font,
		   id = ids.play,
	   ) ||
	   ctx.focus == 0 && ctx.activated == 0 && headless.pressed(ctx.input, .Space) {
		if s.ended do seek, s.elapsed, s.paused = true, 0, false
		else do s.paused = !s.paused
	}
	buf: [56]u8 = ---
	n := len(timecode(buf[:], s.elapsed))
	copy(buf[n:], " / ")
	n += 3
	n += len(timecode(buf[n:], s.duration))
	right := left + w
	volume := s.has_audio && (w >= 411 || compact)
	chapter := s.chapters > 1 && w >= 682
	if volume {
		start := compact ? left + min(w*0.36, 80) + 8 : right - 191
		if right-start >= 136 {
			if button(ctx, start, y + 2, 80, 32, s.muted ? "Unmute" : "Mute", quiet = true, font = font, id = ids.mute) do s.muted = !s.muted
			start += 92
		}
		v := s.muted ? f32(0) : f32(s.volume) / 100
		if ctx.reader != nil do headless.describe(ctx, .Slider, "Volume")
		change, _ := slider(
			ctx,
			{start, y + 7, max(1, right-start-6), 22},
			&v,
			&t.adjusting,
			quiet = true,
			id = ids.volume,
		)
		if change {
			s.volume, s.muted = int(math.round(v * 100)), false
			if ctx.reader != nil {
				level := f32(s.volume) / 100
				// The slider has already reported focus and adjustment.
				headless.read_level(ctx, level, false, false)
			}
		}
		if compact {
			label(ctx, {left+bar.w+8, r.y+6, w-bar.w-8, 30}, string(buf[:n]), p[.Secondary], mono, .Right)
			return
		}
		right -= 203
	} else {
		t.adjusting = false
	}
	if s.has_captions && right - left >= 292 {
		if button(ctx, right - 49, y, 49, 36, "CC", active = s.captions, font = small) do s.captions = !s.captions
		right -= 59
	}
	if chapter && right - left >= 404 {
		tmp: [32]u8 = ---
		copy(tmp[:], "Chapter ")
		digits := strconv.write_int(
			tmp[8:],
			i64(s.chapter + 1),
			10,
		)
		next := s.chapter + 1 < s.chapters ? s.chapter + 1 : -1
		i := pagination(
			ctx,
			{right - 178, y, 178, 36},
			s.chapter - 1,
			next,
			string(tmp[:8 + len(digits)]),
			small,
		)
		if i >= 0 do s.chapter = i
		right -= 186
	}
	if right > left + 101 do label(ctx, {left + 101, y, right - left - 101, 36}, string(buf[:n]), p[.Secondary], mono)
	return
}
