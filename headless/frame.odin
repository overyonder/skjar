/*
Interaction and layout in logical coordinates. Supply an input
snapshot and a timestamp to drive a frame without a window.
*/
package headless

import "core:time"

Rect :: struct #align (16) {
	x, y, w, h: f32,
}

Cursor :: enum u8 {
	Default,
	Pointer,
	Text,
	Resize_EW,
	Resize_NS,
	Resize_NWSE,
	Resize_NESW,
	Move,
	Grab,
	Grabbing,
	Not_Allowed,
}

// The editor holding focus before a Tab owns the input up to that key.
Tab :: struct {
	id:     u64,
	before: int,
}

Frame :: struct {
	now:                       time.Tick,
	// Request another frame while scrolling or animating.
	animating, reduced_motion: bool,
	cursor:                    Cursor,
	width, height:             f32,
	origin:                    [2]f32, // Window location of (0, 0)
	zoom:                      Zoom,
	input:                     ^Input,
	logical_input:             Input,

	// The root clip is always at index zero. A drawing command
	// can retain its clip index until the next frame.
	clips:                     [dynamic]Rect,
	clip_stack:                [dynamic]u32,
	directions, traversal:     ^Directions,
	reader:                    ^Reader,
	candidates:                [dynamic]Candidate,
	surfaces:                  [dynamic]Surface,

	// The height of the bar at the top of the window, and everything in it that
	// answers the pointer. The rest of the bar moves the window.
	bar:                       f32,
	bar_controls:              [dynamic]Rect,

	// Only controls with an explicit ID join the tab order.
	focus, activated:          u64,
	activation_key:            Key,
	tab_order:                 [dynamic]u64,
	tabs:                      [16]Tab,
	tab_count:                 int,
	tab_anchor:                u64,
}

// Reuse storage until destroy_frame. Input coordinates refer to
// surface units, before the user interface zoom is applied.
begin_frame :: proc(
	ctx: ^Frame,
	input: ^Input,
	width, height: f32,
	now: time.Tick,
) {
	ctx.now, ctx.animating, ctx.cursor = now, false, .Default
	if ctx.zoom.scale == 0 {
		ctx.zoom = {
			percent = 100,
			scale   = 1,
		}
	}
	factor := ctx.zoom.scale
	ctx.width = width / factor
	ctx.height = height / factor
	ctx.origin = {}
	ctx.input = input
	if input == nil {
		ctx.logical_input = {}
		ctx.input = &ctx.logical_input
	} else if factor != 1 {
		ctx.logical_input = input^
		ctx.input = &ctx.logical_input
		ctx.input.mouse_x /= factor
		ctx.input.mouse_y /= factor
		ctx.input.press_x /= factor
		ctx.input.press_y /= factor
		ctx.input.release_x /= factor
		ctx.input.release_y /= factor
		ctx.input.context_x /= factor
		ctx.input.context_y /= factor
		if ctx.input.direct_scroll {
			ctx.input.scroll_x /= factor
			ctx.input.scroll_y /= factor
		}
	}
	clear(&ctx.clips)
	clear(&ctx.clip_stack)
	clear(&ctx.bar_controls)
	append(&ctx.clips, Rect{w = ctx.width, h = ctx.height})
	navigate(ctx)
}

set_cursor :: #force_inline proc "contextless" (
	ctx: ^Frame,
	cursor: Cursor,
) {
	ctx.cursor = cursor
}

destroy_frame :: proc(ctx: ^Frame) {
	delete(ctx.clips)
	delete(ctx.clip_stack)
	delete(ctx.tab_order)
	delete(ctx.candidates)
	delete(ctx.surfaces)
	delete(ctx.bar_controls)
	ctx^ = {}
}

// --- Clipping -------------------------------------------------

push_clip :: proc(ctx: ^Frame, x, y, w, h: f32) {
	parent := ctx.clips[current_clip_idx(ctx)]
	x0 := max(x, parent.x)
	y0 := max(y, parent.y)
	x1 := min(x + w, parent.x + parent.w)
	y1 := min(y + h, parent.y + parent.h)
	clipped := Rect {
		x = x0,
		y = y0,
		w = max(x1 - x0, 0),
		h = max(y1 - y0, 0),
	}

	append(&ctx.clip_stack, u32(len(ctx.clips)))
	append(&ctx.clips, clipped)
}

pop_clip :: proc(ctx: ^Frame) {
	pop(&ctx.clip_stack)
}

current_clip_idx :: proc "contextless" (ctx: ^Frame) -> u32 {
	n := len(ctx.clip_stack)
	return n == 0 ? 0 : ctx.clip_stack[n - 1]
}

// Use the same intersection for media requests as for painting and input.
visible_rect :: #force_inline proc(
	ctx: ^Frame,
	x, y, w, h: f32,
) -> bool {
	if w <= 0 || h <= 0 do return false
	if len(ctx.clips) == 0 do return true
	c := ctx.clips[current_clip_idx(ctx)]
	return(
		max(c.x, x) < min(c.x + c.w, x + w) &&
		max(c.y, y) < min(c.y + c.h, y + h) \
	)
}

/*
Tests whether the pointer hovers or clicked inside `(x, y, w, h)`,
respecting the active clip rectangle so clipped rows cannot steal
clicks from surrounding bars.
*/
hit_rect :: proc(
	ctx: ^Frame,
	x, y, w, h: f32,
) -> (
	hovered: bool,
	clicked: bool,
) {
	// A pane that starts in the bar and goes on well below it is no control.
	return over_rect(ctx, x, y, w, h, h <= 2 * ctx.bar)
}

@(private = "file")
over_rect :: proc(
	ctx: ^Frame,
	x, y, w, h: f32,
	control: bool,
) -> (
	hovered: bool,
	clicked: bool,
) {
	inp := ctx.input
	if inp == nil {
		return false, false
	}
	c := ctx.clips[current_clip_idx(ctx)]
	l, t := max(c.x, x), max(c.y, y)
	r, b := min(c.x + c.w, x + w), min(c.y + c.h, y + h)
	if control && t < ctx.bar && l < r && t < b {
		append(&ctx.bar_controls, Rect{
			l + ctx.origin.x, t + ctx.origin.y, r-l, b-t,
		})
	}
	hovered =
		inp.mouse_inside &&
		inp.mouse_x >= l &&
		inp.mouse_x < r &&
		inp.mouse_y >= t &&
		inp.mouse_y < b
	clicked =
		inp.mouse_pressed &&
		inp.press_x >= l &&
		inp.press_x < r &&
		inp.press_y >= t &&
		inp.press_y < b
	return hovered, clicked
}

// --- Activation -----------------------------------------------

Interaction :: struct {
	hovered, focused, pressed: bool,
}

// Use the controls from the last frame to wrap in both
// directions without needing a second layout pass.
@(private = "file")
navigate :: proc(ctx: ^Frame) {
	ctx.activated, ctx.activation_key = 0, .None
	ctx.tab_count = 0
	order := ctx.tab_order[:]
	defer clear(&ctx.tab_order)
	if ctx.input.mouse_pressed || len(order) == 0 {
		ctx.focus, ctx.tab_anchor = 0, 0
		return
	}
	if ctx.input.key_count == 0 do return
	current := -1
	for key, i in input_keys(ctx.input) {
		if key == .Tab {
			if current < 0 {
				anchor :=
					ctx.focus != 0 ? ctx.focus : ctx.tab_anchor
				ctx.tab_anchor = 0
				if anchor != 0 do for id, j in order {
					if id == anchor {
						current = j
						break
					}
				}
				if current < 0 do ctx.focus = 0
			}
			n := ctx.tab_count
			if n < len(ctx.tabs) do ctx.tabs[n] = {ctx.focus, i}
			else do ctx.input.buffer.tabs[n - len(ctx.tabs)] = {ctx.focus, i}
			ctx.tab_count += 1
			ctx.input.consumed += {.Tab}
			if .Shift in stroke(ctx.input, i).modifiers {
				if current < 1 do current = len(order)
				current -= 1
			} else {
				current = (current + 1) % len(order)
			}
			ctx.focus = order[current]
		} else if (key == .Enter || key == .Space) &&
		   !stroke(ctx.input, i).repeat {
			ctx.activated, ctx.activation_key = ctx.focus, key
		}
	}
}

@(private)
tab_at :: #force_inline proc(ctx: ^Frame, i: int) -> Tab {
	if i < len(ctx.tabs) do return ctx.tabs[i]
	return ctx.input.buffer.tabs[i - len(ctx.tabs)]
}

// Return the control that had focus when this key arrived, even
// if Tab moved focus again before the frame was drawn.
key_focus :: proc(ctx: ^Frame, index: int) -> u64 {
	for i in 0 ..< ctx.tab_count {
		tab := tab_at(ctx, i)
		if index <= tab.before do return tab.id
	}
	return ctx.focus
}

// Give a control a stable, nonzero ID to include it in keyboard
// navigation. ID zero leaves keyboard handling to the caller.
pressable :: proc(
	ctx: ^Frame,
	x, y, w, h: f32,
	id: u64 = 0,
	enabled := true,
) -> (
	state: Interaction,
) {
	state.hovered, state.pressed = over_rect(ctx, x, y, w, h, true)
	if ctx.reader != nil do reader_control(ctx, {x, y, w, h}, id, enabled, &state)
	if !enabled {
		state.pressed = false
		return
	}
	if ctx.directions != nil || ctx.traversal != nil {
		if state.focused && ctx.traversal != nil do ctx.traversal.prefer = true
		state.pressed |= add_control(ctx, {x, y, w, h}, id)
	}
	if id != 0 && visible_rect(ctx, x, y, w, h) {
		append(&ctx.tab_order, id)
		if state.pressed || state.focused do ctx.focus = id
		state.focused = ctx.focus == id
		if state.focused && ctx.reader != nil do ctx.reader.build.focus = ctx.reader.last
		if ctx.activated == id {
			ctx.input.consumed += {ctx.activation_key}
			state.pressed = true
		}
	}
	// A press can change content already drawn this frame.
	ctx.animating |= state.pressed
	return
}
