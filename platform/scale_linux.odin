#+build linux
#+private
package platform

// --- Wayland surface scale ------------------------------------

// Older compositors only advertise integer scales per output.
// From wl_surface v6 the compositor chooses for the whole window.
Scale_Output :: struct {
	name, id, version, scale: u32,
	width, height:            i32,
	x, y:                     i32, // RandR desktop origin
	inside, rotated:          bool,
	connector:                [128]u8,
	length:                   int,
}

Surface_Scale :: struct {
	manager, fractional:   u32,
	viewporter, viewport:  u32,
	outputs:               [dynamic]Scale_Output,
	precise, only_outputs: bool,
	buffer:                u32,
	destination:           [2]u32,
}

request_surface_scale :: proc(n: ^Native_Window) -> bool {
	s, w := &n.scaling, &n.wire
	s.buffer = 1
	if s.manager == 0 || s.viewporter == 0 do return true
	s.fractional = wl_alloc_id(w)
	s.viewport = wl_alloc_id(w)
	scale := [2]u32{s.fractional, n.surface_id}
	view := [2]u32{s.viewport, n.surface_id}
	return(
		wl_send_words(
			w,
			s.manager,
			WP_SCALE_MGR_REQ_GET_SCALE,
			scale[:],
		) &&
		wl_send_words(
			w,
			s.viewporter,
			WP_VIEWPORTER_REQ_GET_VIEWPORT,
			view[:],
		) \
	)
}

release_surface_scale :: proc(n: ^Native_Window) {
	s, w := &n.scaling, &n.wire
	if s.fractional != 0 {
		wl_send_words(
			w,
			s.fractional,
			WP_SCALE_REQ_DESTROY,
			nil,
		)
	}
	if s.viewport != 0 {
		wl_send_words(
			w,
			s.viewport,
			WP_VIEWPORT_REQ_DESTROY,
			nil,
		)
	}
	if s.manager != 0 {
		wl_send_words(
			w,
			s.manager,
			WP_SCALE_MGR_REQ_DESTROY,
			nil,
		)
	}
	if s.viewporter != 0 {
		wl_send_words(
			w,
			s.viewporter,
			WP_VIEWPORTER_REQ_DESTROY,
			nil,
		)
	}
	for output in s.outputs {
		if output.version >= 3 {
			wl_send_words(
				w,
				output.id,
				WL_OUTPUT_REQ_RELEASE,
				nil,
			)
		}
	}
}

prefer_scale :: proc(win: ^Window, scale: u32) {
	if scale == 0 || scale == win.scale do return
	win.scale = scale
	win.resized = true
	win.needs_redraw = true
}

surface_scale_event :: proc(
	win: ^Window,
	id, opcode: u32,
	payload: []u8,
) {
	n := &win.native
	s := &n.scaling
	off := 0
	value, ok := wl_read_u32(payload, &off)
	if !ok do return
	if id == s.fractional {
		if opcode == WP_SCALE_EVT_PREFERRED_SCALE && value > 0 {
			s.precise = true
			prefer_scale(win, value)
		}
	} else {
		switch opcode {
		case WL_SURFACE_EVT_PREFERRED_BUFFER_SCALE:
			if !s.precise do prefer_scale(win, value * SCALE_UNIT)
		case WL_SURFACE_EVT_ENTER, WL_SURFACE_EVT_LEAVE:
			for &out in s.outputs {
				if out.id != value do continue
				out.inside = opcode == WL_SURFACE_EVT_ENTER
				win.needs_redraw = true
				prefer_output_scale(win)
				break
			}
		}
	}
}

prefer_output_scale :: proc(win: ^Window) {
	n := &win.native
	if n.scaling.precise ||
	   n.compositor_ver < 3 ||
	   n.compositor_ver >= 6 {
		return
	}
	factor: u32
	for out in n.scaling.outputs {
		if out.inside do factor = max(factor, out.scale)
	}
	// An unmapped surface keeps its last density until it enters
	// another output.
	if factor > 0 do prefer_scale(win, factor * SCALE_UNIT)
}

output_event :: proc(
	win: ^Window,
	id, opcode: u32,
	payload: []u8,
) {
	for &out in win.native.scaling.outputs {
		if out.id != id do continue
		off := 0
		switch opcode {
		case WL_OUTPUT_EVT_GEOMETRY:
			// Five integers, then make, model and transform.
			if len(payload) <= 20 do return
			off = 20
			_, make_ok := wl_read_string(payload, &off)
			_, model_ok := wl_read_string(payload, &off)
			transform, ok := wl_read_u32(payload, &off)
			if make_ok && model_ok && ok {
				out.rotated = transform & 1 != 0
				win.needs_redraw = true
			}
		case WL_OUTPUT_EVT_MODE:
			flags, f := wl_read_u32(payload, &off)
			width, w := wl_read_i32(payload, &off)
			height, h := wl_read_i32(payload, &off)
			if f &&
			   flags & 1 != 0 &&
			   w &&
			   h &&
			   width > 0 &&
			   height > 0 {
				out.width, out.height = width, height
				win.needs_redraw = true
			}
		case WL_OUTPUT_EVT_NAME:
			label, ok := wl_read_string(payload, &off)
			if ok && len(label) <= len(out.connector) {
				out.length = copy(out.connector[:], label)
				win.needs_redraw = true
			}
		case WL_OUTPUT_EVT_SCALE:
			if factor, ok := wl_read_u32(payload, &off); ok {
				out.scale = factor
				prefer_output_scale(win)
			}
		}
		break
	}
}

remove_output :: proc(win: ^Window, name: u32) {
	n := &win.native
	for out, i in n.scaling.outputs {
		if out.name != name do continue
		if out.version >= 3 {
			wl_send_words(
				&n.wire,
				out.id,
				WL_OUTPUT_REQ_RELEASE,
				nil,
			)
		}
		if out.id == n.marquee.layer.output do close_layer(n)
		if out.id == n.marquee.refused do n.marquee.refused = 0
		unordered_remove(&n.scaling.outputs, i)
		win.needs_redraw = true
		prefer_output_scale(win)
		return
	}
}

// Send state with the matching attachment, never with the old
// buffer. Fractional scaling uses a logical viewport at scale 1.
set_buffer_scale :: proc(win: ^Window) -> bool {
	n := &win.native
	s, w := &n.scaling, &n.wire
	buffer := win.scale / SCALE_UNIT
	destination: [2]u32
	if win.scale % SCALE_UNIT != 0 ||
	   n.compositor_ver < 3 && buffer != 1 {
		buffer = 1
		destination = {win.width, win.height}
	}
	if s.buffer != buffer {
		args := [1]u32{buffer}
		if !wl_send_words(
			w,
			n.surface_id,
			WL_SURFACE_REQ_SET_BUFFER_SCALE,
			args[:],
		) {
			return false
		}
		s.buffer = buffer
	}
	if s.destination != destination {
		args := destination
		// (-1, -1) clears a previously set destination.
		if args == {} do args = {max(u32), max(u32)}
		if !wl_send_words(
			w,
			s.viewport,
			WP_VIEWPORT_REQ_SET_DESTINATION,
			args[:],
		) {
			return false
		}
		s.destination = destination
	}
	return true
}
