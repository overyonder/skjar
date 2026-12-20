package platform

// Native handles stay at a fixed address, even as windows are added.
// All operations except wake_dispatcher run on the opening thread.
Dispatcher :: struct {
	windows: [dynamic]^Window,
	native:  Native_Dispatcher,
}

open_dispatcher :: proc(d: ^Dispatcher) -> bool {
	return _open_dispatcher(d)
}

close_dispatcher :: proc(d: ^Dispatcher) {
	_close_dispatcher(d)
	delete(d.windows)
	d^ = {}
}

wake_dispatcher :: proc(d: ^Dispatcher) {
	_wake_dispatcher(d)
}

attach :: proc(d: ^Dispatcher, w: ^Window) {
	append(&d.windows, w)
	_reserve_dispatcher(d)
}

detach :: proc(d: ^Dispatcher, w: ^Window) {
	for win, i in d.windows {
		if win == w {
			ordered_remove(&d.windows, i)
			return
		}
	}
}

// One wait covers the whole thread, including windows without a
// current draw callback and workers that finish between frames.
dispatch :: proc(d: ^Dispatcher, timeout_ms: i32 = -1) -> bool {
	return _dispatch(d, timeout_ms)
}
