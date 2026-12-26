package skjar

import "core:math"
import "core:time"
import "headless"
import "gpu"

// A small direct cache follows visible controls. It holds no heap
// references and never grows with the size of the data set.
// Recycled or scrolled positions start in their actual state.
Motion :: struct {
	sequence: u64,
	scene:    u64,
	tracks:   [512]Track,
	layers:   [Layer]Entrance,
}

Track :: struct {
	key, frame:  u64,
	start:       time.Tick,
	from, value: f32,
	target:      bool,
}

Reaction :: enum u8 {
	Hover,
	Select,
	Check,
	Switch,
	Expand,
	Divider,
	Press,
	Focus,
}
Layer    :: enum u8 {
	Page,
	Panel,
	Modal,
	Popup,
	Banner,
	Editor,
	Content,
}

Entrance :: struct {
	id, frame: u64,
	start:     time.Tick,
}

Reveal :: struct {
	first:  int,
	rest:   f32,
	prefix: [dynamic]gpu.UI_Quad,
}

ease_out :: #force_inline proc(value: f32) -> f32 {
	x := 1 - clamp(value, 0, 1)
	return 1 - x * x * x
}

// An independent scalar transition. Its initial value defaults to zero.
// A new target starts at the current point, including between draws.
Tween :: struct {
	value:    f32,
	from:     f32,
	target:   f32,
	start:    time.Tick,
	duration: time.Duration,
}

animate :: proc(
	f: ^Frame,
	t: ^Tween,
	target: f32,
	duration: time.Duration,
) -> f32 {
	if f.reduced_motion || duration <= 0 {
		t^ = {
			value  = target,
			target = target,
		}
		return target
	}
	if t.duration > 0 {
		elapsed := time.tick_diff(t.start, f.now)
		if elapsed >= t.duration {
			t.value, t.duration = t.target, 0
		} else {
			t.value =
				t.from +
				(t.target - t.from) *
					ease_out(f32(elapsed) / f32(t.duration))
		}
	}
	if t.target != target ||
	   (t.duration == 0 && t.value != target) {
		t.from, t.target, t.start = t.value, target, f.now
		t.duration = duration if t.value != target else 0
	}
	if t.duration > 0 do f.animating = true
	return t.value
}

reaction :: proc(
	ctx: ^Context,
	x, y: f32,
	role: Reaction,
	target: bool,
	identity: u64 = 0,
) -> f32 {
	if ctx.reduced_motion do return f32(int(target))
	m := &ctx.motion
	key :=
		u64(role) +
		u64(u32(i32(x * 2))) * 13 +
		u64(u32(i32(y * 2))) * 0x100001
	key ~=
		(m.scene * 0x9e3779b97f4a7c15) ~
		(identity * 0xd6e8feb86659fd93)
	bucket := int((key * 0x9e3779b97f4a7c15) >> 55)
	slot := bucket
	for i in 0 ..< 6 {
		at := (bucket + i) & 511
		entry := &m.tracks[at]
		if entry.key == key ||
		   entry.frame + 1 < m.sequence ||
		   entry.frame == 0 {
			slot = at
			break
		}
	}
	t := &m.tracks[slot]
	if t.key != key ||
	   t.frame == 0 ||
	   t.frame + 1 < m.sequence {
		t^ = {
			key    = key,
			value  = f32(int(target)),
			target = target,
		}
	}
	t.frame = m.sequence
	if t.target != target {
		t.start, t.from, t.target = ctx.now, t.value, target
	}
	if t.start != {} {
		duration :=
			role == .Hover || role == .Press ? 90 * time.Millisecond : 140 * time.Millisecond
		age := time.tick_diff(t.start, ctx.now)
		if age >= duration {
			t.value, t.start = f32(int(target)), {}
		} else {
			progress := ease_out(f32(age) / f32(duration))
			t.value =
				t.from + (f32(int(target)) - t.from) * progress
			ctx.animating = true
		}
	}
	return t.value
}

control_fill :: proc(
	ctx: ^Context,
	x, y: f32,
	base: u32,
	over, on: bool,
	hover: u32,
	identity: u64 = 0,
) -> u32 {
	hot := reaction(ctx, x, y, .Hover, over, identity)
	chosen := reaction(ctx, x, y, .Select, on, identity)
	return mix_colour(
		mix_colour(base, hover, hot),
		ctx.theme.palette[.Selection],
		chosen,
	)
}

// Only the short entrance alters emitted vertices. Text measurement,
// clipping, hit regions, visible row ranges and scroll limits never move.
reveal :: proc(
	ctx: ^Context,
	layer: Layer,
	id: u64,
	duration := 150 * time.Millisecond,
) -> (
	r: Reveal,
) {
	if ctx.reduced_motion do return
	m := &ctx.motion
	e := &m.layers[layer]
	if e.id != id || e.frame == 0 || e.frame + 1 < m.sequence {
		e.id = id
		e.start = ctx.now
		// A page already moves its children. Keep the first presentation
		// crisp even when the compositor suspends a hidden workspace.
		if m.sequence == 1 ||
		   (layer == .Content || layer == .Panel) &&
			   m.layers[.Page].start != {} {
			e.start = {}
		}
	}
	e.frame = m.sequence
	if e.start == {} do return
	age := time.tick_diff(e.start, ctx.now)
	if age >= duration {
		e.start = {}
		return
	}
	// Only an active transition needs to read its quads again. Stage
	// this range on the CPU so we never read back across the GPU bus.
	// Nested transitions already share the outer range.
	if ctx.mapped {
		r.prefix, ctx.quads, ctx.scratch =
			ctx.quads, ctx.scratch, nil
		ctx.mapped = false
		clear(&ctx.quads)
	}
	r.first = len(ctx.quads)
	r.rest = 1 - ease_out(f32(age) / f32(duration))
	ctx.animating = true
	return
}

finish_reveal :: proc(
	ctx: ^Context,
	r: Reveal,
	dx, dy: f32,
	fade := f32(0.34),
) {
	defer {
		if raw_data(r.prefix) != nil {
			ctx.scratch, ctx.quads = ctx.quads, r.prefix
			ctx.mapped = true
			append(&ctx.quads, ..ctx.scratch[:])
		}
	}
	if r.rest <= 0 || ctx.reduced_motion do return
	alpha := u32(256 * (1 - fade * r.rest))
	x := math.round(dx * r.rest * ctx.density.x) * ctx.pixel.x
	y := math.round(dy * r.rest * ctx.density.y) * ctx.pixel.y
	for &q in ctx.quads[r.first:] {
		q.rect.x += x
		q.rect.y += y
		q.color =
			(q.color & 0xffffff) |
			(((q.color >> 24) * alpha >> 8) << 24)
		q.border_color =
			(q.border_color & 0xffffff) |
			(((q.border_color >> 24) * alpha >> 8) << 24)
	}
}

// The leading edge is the actual byte or file count. An indeterminate
// operation uses a moving segment instead of inventing a percentage.
progress_bar :: proc(ctx: ^Context, x, y, w, h, fraction: f32) {
	if ctx.reader != nil do headless.read_progress(ctx, {x, y, w, h}, fraction)
	push_rect(
		ctx,
		x,
		y,
		w,
		h,
		ctx.theme.palette[.Border],
		h / 2,
	)
	if fraction < 0 {
		if ctx.reduced_motion {
			push_rect(ctx, x+w*0.39, y, w*0.22, h, ctx.theme.palette[.Accent], h/2)
			return
		}
		cycle :=
			f32(
				i64(time.tick_diff({}, ctx.now)) %
				i64(1750 * time.Millisecond),
			) /
			f32(1750 * time.Millisecond)
		offset := 0.5 - 0.5 * math.cos(cycle * 2 * math.PI)
		push_rect(
			ctx,
			x + offset * w * 0.78,
			y,
			w * 0.22,
			h,
			ctx.theme.palette[.Accent],
			h / 2,
		)
		ctx.animating = true
		return
	}
	width := w * clamp(fraction, 0, 1)
	push_rect(
		ctx,
		x,
		y,
		width,
		h,
		ctx.theme.palette[.Accent],
		h / 2,
	)
	if ctx.reduced_motion || width < 12 || width >= w do return
	t :=
		f32(
			i64(time.tick_diff({}, ctx.now)) %
			i64(1200 * time.Millisecond),
		) /
		f32(1200 * time.Millisecond)
	span := min(width * 0.45, 82)
	push_rect(
		ctx,
		x + t * (width - span),
		y,
		span,
		h,
		ctx.theme.palette[.Accent_Hover],
		h / 2,
		alpha = u8(155 * 4 * t * (1 - t)),
	)
	ctx.animating = true
}
