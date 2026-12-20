#+build windows, darwin
package platform

import "base:runtime"

Appearance :: struct {
	scheme: enum u32 {
		Default,
		Dark,
		Light,
	},
}

Marquee_Frame :: struct {
	reserved: u32,
	pixels:   []u32,
	w, h:     int,
	key:      u64,
	inner:    [2]int,
}

map_marquee :: proc(f: ^Marquee_Frame) -> bool {
	if f.pixels == nil do f.pixels = make([]u32, MARQUEE_BYTES / 4, runtime.heap_allocator())
	return f.pixels != nil
}
