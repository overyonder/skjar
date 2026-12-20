package skjar

import "core:mem"
import "core:strings"
import "platform"

Key_Down       :: platform.Key_Down
Key_Up         :: platform.Key_Up
Text_Input     :: platform.Text_Input
Composition    :: platform.Composition
Files_Dropped  :: platform.Files_Dropped
Close_Request  :: platform.Close_Request
Focus_Changed  :: platform.Focus_Changed
Pointer_Moved  :: platform.Pointer_Moved
Pointer_Button :: platform.Pointer_Button
Scrolled       :: platform.Scrolled
Resized        :: platform.Resized
Event_Data     :: platform.Event_Data

Event :: struct {
	window: ^Window,
	data:   Event_Data,
}

// Opt in at open. Retain the current slice even if an OS call or
// presentation dispatches a synchronous message during a draw.
events :: proc(d: ^Desktop) -> []Event {
	if d.log == nil do return nil
	return d.log.batch[d.log.read].items[:]
}

@(private)
Event_Batch :: struct {
	items:   [dynamic]Event,
	storage: mem.Dynamic_Arena,
}

@(private)
Event_Log :: struct {
	read:  int,
	batch: [2]Event_Batch,
}

@(private)
create_log :: proc() -> ^Event_Log {
	log := new(Event_Log)
	for &b in log.batch {
		b.items = make([dynamic]Event, 0, 32)
		mem.dynamic_arena_init(
			&b.storage,
			block_size = 4096,
			out_band_size = 2048,
			minimum_alignment = 1,
		)
	}
	return log
}

@(private)
destroy_log :: proc(log: ^Event_Log) {
	for &b in log.batch {
		delete(b.items)
		mem.dynamic_arena_destroy(&b.storage)
	}
	free(log)
}

@(private)
record_event :: proc(n: ^platform.Window, data: Event_Data) {
	w := (^Window)(n.owner)
	log := w.desktop.log
	b := &log.batch[1 - log.read]
	event := Event{w, data}
	#partial switch v in data {
	case Text_Input:
		event.data = Text_Input {
			strings.clone(
				v.text,
				mem.dynamic_arena_allocator(&b.storage),
			),
		}
	case Composition:
		event.data = Composition {
			strings.clone(
				v.text,
				mem.dynamic_arena_allocator(&b.storage),
			),
		}
	case Files_Dropped:
		a := mem.dynamic_arena_allocator(&b.storage)
		paths := make([]string, len(v.paths), a)
		for path, i in v.paths do paths[i] = strings.clone(path, a)
		event.data = Files_Dropped{paths}
	case Close_Request:
		// Event readers explicitly accept the request with close(w).
		n.should_close = false
	}
	append(&b.items, event)
}

@(private)
pending_events :: proc(log: ^Event_Log) -> bool {
	return len(log.batch[1 - log.read].items) > 0
}

@(private)
publish_events :: proc(log: ^Event_Log) {
	b := &log.batch[log.read]
	clear(&b.items)
	mem.dynamic_arena_reset(&b.storage)
	log.read = 1 - log.read
}

@(private)
discard_pending :: proc(log: ^Event_Log, w: ^Window) {
	b := &log.batch[1 - log.read]
	count := 0
	for e, i in b.items {
		if e.window != w {
			if i != count do b.items[count] = e
			count += 1
		}
	}
	resize(&b.items, count)
}
