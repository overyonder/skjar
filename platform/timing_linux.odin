#+private
package platform

// Coalesce input between compositor frames. Only a benchmark
// also subscribes to timestamps for the buffers we present.
request_frame :: proc(win: ^Window) -> bool {
	t := &win.timing
	assert(t.callback == 0)
	w := &win.native.wire
	t.callback = wl_alloc_id(w)
	callback := [1]u32{t.callback}
	if !wl_send_words(w, win.native.surface_id, WL_SURFACE_REQ_FRAME, callback[:]) do return false
	when PROFILE_UI do return request_timing(win)
	return true
}

when PROFILE_UI {
	// --- Wayland presentation feedback ------------------------

	WP_PRESENTATION_FEEDBACK :: 1
	WP_FEEDBACK_PRESENTED    :: 1
	WP_FEEDBACK_DISCARDED    :: 2

	request_timing :: proc(win: ^Window) -> bool {
		t := &win.timing
		w := &win.native.wire
		assert(t.manager != 0)
		id := wl_alloc_id(w)
		for &slot, i in t.pending {
			if slot != 0 do continue
			slot = id
			t.inputs[i] = t.input_ns
			t.sent += 1
			args := [2]u32{win.native.surface_id, id}
			return wl_send_words(
				w,
				t.manager,
				WP_PRESENTATION_FEEDBACK,
				args[:],
			)
		}
		return false
	}

	receive_timing :: proc(
		t: ^Presentation,
		id, opcode: u32,
		payload: []u8,
	) -> bool {
		if id == t.manager && opcode == 0 {
			assert(len(payload) >= 4)
			t.clock_id, t.clock_known =
				(cast(^u32)raw_data(payload))^, true
			return true
		}
		for &slot, i in t.pending {
			if id != slot do continue
			switch opcode {
			case WP_FEEDBACK_DISCARDED:
				slot = 0
				t.discarded += 1
			case WP_FEEDBACK_PRESENTED:
				slot = 0
				assert(len(payload) >= 28)
				time := cast(^[7]u32)raw_data(payload)
				seconds := u64(time[0]) << 32 | u64(time[1])
				if len(t.submitted) > 0 do t.submitted[t.received] = t.inputs[i]
				t.timestamps[t.received] =
					seconds * 1_000_000_000 + u64(time[2])
				t.received += 1
			}
			return true
		}
		return false
	}
}
