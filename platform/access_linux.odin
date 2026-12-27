package platform

import "../headless"
import "base:runtime"
import "core:os"
import "core:time"
import "core:unicode/utf8"

@(private)
Access_Bus :: struct {
	bus:          Bus,
	status, path: u32,
	embed, id:    u32,
	registry:     [64]u8,
	named:        int,
	position:     [2]i32,
	active, pending, retry, awaiting, override: bool,
	restart: time.Tick,
	delay: i32,
	stale:        [dynamic]u64,
}

@(private)
A11Y :: "org.a11y.Bus"
@(private)
A11Y_PATH :: "/org/a11y/bus"
@(private)
PROPERTIES :: "org.freedesktop.DBus.Properties"

@(private)
watch_access :: proc(win: ^Window) {
	s := &win.appearance
	address := os.get_env("AT_SPI_BUS_ADDRESS", context.temp_allocator)
	if address != "" {
		s.access.override = true
		start_access(win, address)
		return
	}
	if !s.bus.open do return
	w := bus_call(&s.bus, BUS, BUS_PATH, BUS, "AddMatch", "s", answer = false)
	put_string(&w, "type='signal',sender='org.a11y.Bus',path='/org/a11y/bus',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'")
	end_call(&w)
	w = bus_call(&s.bus, BUS, BUS_PATH, BUS, "AddMatch", "s", answer = false)
	put_string(&w, "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.a11y.Bus'")
	end_call(&w)
	ask_access(win)
}

@(private)
ask_access :: proc(win: ^Window) {
	s := &win.appearance
	if !s.bus.open do return
	w := bus_call(&s.bus, A11Y, A11Y_PATH, PROPERTIES, "Get", "ss")
	put_string(&w, "org.a11y.Status")
	put_string(&w, "IsEnabled")
	s.access.status = end_call(&w)
}

@(private)
start_access :: proc(win: ^Window, address: string) {
	a := &win.appearance.access
	if address == "" || a.bus.open do return
	context.allocator = runtime.heap_allocator()
	if !open_bus_at(&a.bus, address) {
		if a.override do retry_override(a)
		return
	}
	if win.reader == nil do win.reader = headless.new_reader()
	a.stale.allocator = context.allocator
	if win.native.x11.open {
		p := win.native.pixels
		x11_configure(win, i32(p.x), i32(p.y))
	}
	win.needs_redraw = true
}

@(private)
access_status :: proc(win: ^Window, m: ^Bus_Message) -> bool {
	a := &win.appearance.access
	if m.kind == .Signal && m.iface == BUS && m.member == "NameOwnerChanged" && m.contents == "sss" {
		if bus_string(&m.body) != A11Y do return false
		bus_string(&m.body)
		if bus_string(&m.body) != "" && !a.bus.open do ask_access(win)
		return true
	}
	if m.kind == .Return && m.reply == a.path && m.contents == "s" {
		start_access(win, bus_string(&m.body))
		return true
	}
	body := &m.body
	if m.kind == .Signal && m.iface == PROPERTIES && m.path == A11Y_PATH &&
	   m.member == "PropertiesChanged" && m.contents == "sa{sv}as" {
		if bus_string(body) != "org.a11y.Status" do return false
		size := int(bus_u32(body))
		bus_align(body, 8)
		stop := body.at + size
		for body.at < stop && !body.bad {
			bus_align(body, 8)
			if bus_string(body) == "IsEnabled" do break
			bus_skip(body, bus_signature(body))
		}
		if body.bad || body.at >= stop do return true
	} else if m.kind != .Return || m.reply != a.status || m.contents != "v" {
		return false
	}
	if bus_signature(body) != "b" do return true
	on := bus_u32(body)
	if body.bad do return true
	if on == 0 {
		end_access(win)
	} else if !a.bus.open {
		w := bus_call(&win.appearance.bus, A11Y, A11Y_PATH, A11Y, "GetAddress")
		a.path = end_call(&w)
	}
	return true
}

@(private)
embed_reader :: proc(win: ^Window) {
	a := &win.appearance.access
	b := &a.bus
	if !b.open || b.length == 0 || a.embed != 0 || a.awaiting || len(win.reader.public.items) < 2 do return
	w := bus_call(b, REGISTRY, ROOT, "org.a11y.atspi.Socket", "Embed", "(so)")
	put_ref(&w, 0)
	a.embed = end_call(&w)
}

@(private)
end_access :: proc(win: ^Window) {
	a := &win.appearance.access
	close_bus(&a.bus)
	delete(a.stale)
	a^ = {position = a.position}
	headless.destroy_reader(win.reader)
	win.reader = nil
}

// An explicit AT_SPI_BUS_ADDRESS may have no desktop session
// bus behind it. Retry a missing socket in the existing poll,
// backing off until Embed succeeds. Connected windows need no timer.
@(private)
retry_override :: proc(a: ^Access_Bus) {
	a.override = true
	a.delay = clamp(a.delay*2, 125, 8000)
	a.restart = time.tick_now()
}

@(private)
access_timeout :: proc(win: ^Window, timeout: i32) -> i32 {
	a := &win.appearance.access
	if a.restart == {} do return timeout
	elapsed := time.tick_since(a.restart) / time.Millisecond
	if elapsed >= time.Duration(a.delay) {
		a.restart = {}
		start_access(win, os.get_env("AT_SPI_BUS_ADDRESS", context.temp_allocator))
		return 0
	}
	left := a.delay - i32(elapsed)
	return left if timeout < 0 else min(left, timeout)
}

// The session bus can provide a new socket when the registry
// restarts. Only try once per disconnect until Embed succeeds.
@(private)
lose_access :: proc(win: ^Window) {
	a := &win.appearance.access
	retry, override, delay := !a.retry, a.override, a.delay
	end_access(win)
	if override {
		a.delay = delay
		retry_override(a)
		return
	}
	if !retry do return
	a.retry = true
	ask_access(win)
	s := &win.appearance
	if flush_bus(&s.bus) do s.fd = bus_events(&s.bus)
}

// The reader has its own bus. Never wait for a request or
// an answer inside a frame, including at startup.
@(private)
process_access :: proc(win: ^Window) {
	a := &win.appearance.access
	b := &a.bus
	if !fill_bus(b) {
		lose_access(win)
		return
	}
	for {
		if len(b.out) >= BUS_LONGEST && (!flush_bus(b) || len(b.out) != 0) do break
		m, size := next_message(b) or_break
		if m.kind == .Return && m.reply == b.hello {
			w := bus_call(b, BUS, BUS_PATH, BUS, "AddMatch", "s", answer = false)
			put_string(&w, "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.a11y.atspi.Registry'")
			end_call(&w)
			embed_reader(win)
		} else if m.kind == .Signal && m.iface == BUS && m.member == "NameOwnerChanged" &&
		          m.contents == "sss" && bus_string(&m.body) == REGISTRY {
			previous, current := bus_string(&m.body), bus_string(&m.body)
			if previous != "" do a.embed, a.named = 0, 0
			a.awaiting = current == ""
			if !a.awaiting do embed_reader(win)
		} else if m.kind == .Error && m.reply == a.embed {
			a.embed, a.awaiting = 0, true
		} else if m.kind == .Return && m.reply == a.embed {
			a.named = copy(a.registry[:], bus_string(&m.body))
			a.retry, a.delay = false, 0
		} else if m.kind == .Call {
			atspi_call(win, &m)
		}
		drop_message(b, size)
	}
	if !flush_bus(b) {
		lose_access(win)
		return
	}
	if len(b.out) == 0 && a.pending do win.needs_redraw = true
}

@(private)
reader_event :: proc(b: ^Bus, s: ^headless.Scene, i: int, event, detail: string, v: int, text := "", length := 0) {
	buf: [64]u8
	w := bus_call(b, "", access_path(i, buf[:], s.items[i].serial), "org.a11y.atspi.Event.Object",
	              event, "siiva{sv}", false, .Signal)
	put_string(&w, detail)
	put_u32(&w, u32(v))
	put_u32(&w, u32(length))
	if detail == "accessible-value" {
		put_signature(&w, "d")
		put_level(&w, headless.accessible_level(s.items[i].level))
	} else if event == "PropertyChange" || event == "TextChanged" {
		put_signature(&w, "s")
		put_string(&w, text)
	} else {
		put_signature(&w, "i")
		put_u32(&w, 0)
	}
	close_array(&w, open_array(&w, 8))
	end_call(&w)
}

// AT-SPI offsets count characters, even though the editor
// stores UTF-8 byte offsets. Never send password changes.
@(private)
changed_text :: proc(bus: ^Bus, s: ^headless.Scene, i: int, previous, current: string) {
	start, count := 0, 0
	for start < min(len(previous), len(current)) {
		a, size := utf8.decode_rune_in_string(previous[start:])
		b, n := utf8.decode_rune_in_string(current[start:])
		if a != b || size != n do break
		start += size
		count += 1
	}
	before, after := previous[start:], current[start:]
	for len(before) > 0 && len(after) > 0 {
		a, size := utf8.decode_last_rune_in_string(before)
		b, n := utf8.decode_last_rune_in_string(after)
		if a != b || size != n do break
		before, after = before[:len(before)-size], after[:len(after)-size]
	}
	if len(before) > 0 do reader_event(bus, s, i, "TextChanged", "delete", count, before, utf8.rune_count_in_string(before))
	if len(after) > 0 do reader_event(bus, s, i, "TextChanged", "insert", count, after, utf8.rune_count_in_string(after))
}

publish_access :: proc(win: ^Window) {
	a := &win.appearance.access
	b := &a.bus
	if !b.open || b.length == 0 do return
	if a.embed == 0 {
		embed_reader(win)
		if !flush_bus(b) do lose_access(win)
		return
	}
	s, old := &win.reader.public, &win.reader.build
	// Never queue a stream of frames behind a stalled client.
	// Save only the identities it saw. Once writable, replace
	// that cache with the latest frame and current focus.
	if len(b.out) != 0 {
		if !a.pending {
			resize(&a.stale, len(old.items))
			for n, j in old.items do a.stale[j] = n.serial
			a.pending = true
		}
		return
	}
	refresh := a.pending
	a.pending = false
	changed := refresh || len(s.items) != len(old.items)
	last := refresh ? len(a.stale) : len(old.items)
	for j := last-1; j >= 2; j -= 1 {
		serial := refresh ? a.stale[j] : old.items[j].serial
		if j < len(s.items) && s.items[j].serial == serial do continue
		w := bus_call(b, "", CACHE_PATH, CACHE, "RemoveAccessible", "(so)", false, .Signal)
		put_ref(&w, j, serial)
		end_call(&w)
		changed = true
	}
	for n, i in s.items {
		new_item := refresh || i >= len(old.items) || n.serial != old.items[i].serial
		prev: headless.Accessible
		if !new_item do prev = old.items[i]
		name := headless.phrase(s, n.title)
		label_changed := !new_item && name != headless.phrase(old, prev.title)
		if new_item || n.role != prev.role || label_changed || i == 1 && changed {
			w := bus_call(b, "", CACHE_PATH, CACHE, "AddAccessible", ITEM_SIGNATURE, false, .Signal)
			put_cache_item(&w, win, i)
			end_call(&w)
		}
		if new_item do continue
		if label_changed {
			reader_event(b, s, i, "PropertyChange", "accessible-name", 0, name)
			changed = true
		}
		if (n.toggle == .On) != (prev.toggle == .On) {
			state := n.role == .Tab ? "selected" : "checked"
			reader_event(b, s, i, "StateChanged", state, int(n.toggle == .On))
		}
		if (n.toggle == .Mixed) != (prev.toggle == .Mixed) {
			reader_event(
				b, s, i, "StateChanged", "indeterminate",
				int(n.toggle == .Mixed),
			)
		}
		if n.disabled != prev.disabled {
			reader_event(b, s, i, "StateChanged", "enabled", int(!n.disabled))
		}
		// On first focus Orca reads the label and current value together.
		// A second announcement would interrupt the label.
		if i == s.adjusted && i == s.focus && i == old.focus && n.level != prev.level {
			reader_event(b, s, i, "PropertyChange",
				"accessible-value", 0)
		}
		if editable(n) && n.role == prev.role && s.focus == i {
			value, previous := headless.phrase(s, n.value), headless.phrase(old, prev.value)
			if value != previous do changed_text(b, s, i, previous, value)
			if n.caret != prev.caret {
				at := utf8.rune_count_in_string(value[:clamp(int(n.caret), 0, len(value))])
				reader_event(b, s, i, "TextCaretMoved", "", at)
			}
			if (n.mark != n.caret || prev.mark != prev.caret) && (n.mark != prev.mark || n.caret != prev.caret) {
				reader_event(b, s, i, "TextSelectionChanged", "", 0)
			}
		}
	}
	if changed do reader_event(b, s, 1, "VisibleDataChanged", "", 0)
	if win.focused != a.active {
		a.active = win.focused
		reader_event(b, s, 1, "StateChanged", "active", int(a.active))
	}
	if refresh || headless.focus_changed(s, old) {
		if !refresh && old.focus != 0 do reader_event(b, old, old.focus, "StateChanged", "focused", 0)
		if s.focus != 0 do reader_event(b, s, s.focus, "StateChanged", "focused", 1)
	}
	if !flush_bus(b) do lose_access(win)
}
