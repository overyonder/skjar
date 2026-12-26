#+private
package platform

import "base:intrinsics"
import "core:os"
import "core:strings"
import "core:sys/linux"

/*
Speaks D-Bus over the session's socket: enough of it to call a method, hear a
signal and read what comes back. Everything is little-endian and aligned to
its own size, counted from the start of the message.

Nothing waits. What the socket won't take yet stays in `out` until the
display poll says that there's room again.
*/
Bus :: struct {
	fd:     linux.Fd,
	open:   bool,
	greets: bool, // Still in the text exchange before the first message
	serial: u32,
	hello:  u32,
	name:   [64]u8, // What the bus calls us, once it has answered
	length: int,
	input:  [dynamic]u8,
	out:    [dynamic]u8,
}

BUS         :: "org.freedesktop.DBus"
BUS_PATH    :: "/org/freedesktop/DBus"
// No answer to our questions comes near this.
BUS_LONGEST :: 1 << 20

Bus_Kind :: enum u8 {
	None,
	Call,
	Return,
	Error,
	Signal,
}

Bus_Message :: struct {
	kind:                          Bus_Kind,
	serial, reply:                 u32,
	sender:                        string,
	path, iface, member, contents: string,
	body:                          Bus_Reader,
}

// --- Connection -----------------------------------------------

open_bus :: proc(b: ^Bus) -> bool {
	return open_bus_at(b, os.get_env("DBUS_SESSION_BUS_ADDRESS", context.temp_allocator))
}

open_bus_at :: proc(b: ^Bus, addresses: string) -> bool {
	list := addresses
	named := list != ""
	for address in strings.split_iterator(&list, ";") {
		kind, _, keys := strings.partition(address, ":")
		if kind != "unix" do continue
		for item in strings.split_iterator(&keys, ",") {
			key, _, value := strings.partition(item, "=")
			if (key == "path" || key == "abstract") && connect_bus(b, bus_unescape(value), key == "abstract") do return true
		}
	}
	if named do return false
	folder := os.get_env("XDG_RUNTIME_DIR", context.temp_allocator)
	return folder != "" && connect_bus(b, strings.concatenate({folder, "/bus"}, context.temp_allocator), false)
}

@(private = "file")
bus_unescape :: proc(s: string) -> string {
	plain := make([dynamic]u8, 0, len(s), context.temp_allocator)
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		if c == '%' && i + 2 < len(s) {
			c = bus_digit(s[i + 1]) << 4 | bus_digit(s[i + 2])
			i += 2
		}
		append(&plain, c)
	}
	return string(plain[:])
}

@(private = "file")
bus_digit :: proc(c: u8) -> u8 {
	return c <= '9' ? c - '0' : (c | 32) - 'a' + 10
}

// An abstract name starts with a zero, and all of it counts.
connect_local :: proc(fd: linux.Fd, name: string, abstract: bool) -> bool {
	addr := linux.Sock_Addr_Un{sun_family = .UNIX}
	at := int(abstract)
	if name == "" || at + len(name) >= len(addr.sun_path) do return false
	copy(addr.sun_path[at:], name)
	size := size_of(addr.sun_family) + at + len(name) + int(!abstract)
	return intrinsics.syscall(linux.SYS_connect, uintptr(fd), uintptr(&addr), uintptr(size)) == 0
}

@(private = "file")
connect_bus :: proc(b: ^Bus, name: string, abstract: bool) -> bool {
	fd, problem := linux.socket(.UNIX, .STREAM, {.CLOEXEC, .NONBLOCK}, {})
	if problem != .NONE do return false
	if !connect_local(fd, name, abstract) {
		linux.close(fd)
		return false
	}
	b^ = {
		fd     = fd,
		open   = true,
		greets = true,
	}
	b.input.allocator, b.out.allocator = context.allocator, context.allocator
	// Let the bus take our identity from the socket itself. The number that we
	// know ourselves by can be another one outside a container.
	append(&b.out, "\x00AUTH EXTERNAL\r\nDATA\r\nBEGIN\r\n")
	hello := bus_call(b, BUS, BUS_PATH, BUS, "Hello")
	b.hello = end_call(&hello)
	return flush_bus(b)
}

close_bus :: proc(b: ^Bus) {
	if !b.open do return
	linux.close(b.fd)
	delete(b.input)
	delete(b.out)
	b^ = {}
}

flush_bus :: proc(b: ^Bus) -> bool {
	for b.open && len(b.out) > 0 {
		n, problem := linux.send(b.fd, b.out[:], {.NOSIGNAL})
		if problem == .EAGAIN do break
		if problem == .EINTR do continue
		if problem != .NONE || n <= 0 {
			close_bus(b)
			return false
		}
		remove_range(&b.out, 0, n)
	}
	return b.open
}

bus_events :: proc(b: ^Bus) -> linux.Poll_Fd {
	return {fd = b.fd, events = len(b.out) > 0 ? {.IN, .OUT} : {.IN}}
}

// Read what has arrived. Then ask next_message until it has no more.
fill_bus :: proc(b: ^Bus) -> bool {
	for b.open {
		used := len(b.input)
		if used >= BUS_LONGEST do break
		resize(&b.input, used + 4096)
		n, problem := linux.recv(b.fd, b.input[used:], {})
		resize(&b.input, used + max(0, n))
		if problem == .EINTR do continue
		if problem == .EAGAIN do return flush_bus(b)
		if problem != .NONE || n <= 0 do break
	}
	close_bus(b)
	return false
}

// What it returns points into the input. Call drop_message after using it.
next_message :: proc(b: ^Bus) -> (m: Bus_Message, size: int, ok: bool) {
	if b.greets {
		// One line ends the text: "OK" and the bus's own number.
		text := string(b.input[:])
		for {
			end := strings.index(text, "\r\n")
			if end < 0 do return
			line := text[:end]
			text = text[end + 2:]
			if strings.has_prefix(line, "DATA") do continue
			if !strings.has_prefix(line, "OK") {
				close_bus(b)
				return
			}
			remove_range(&b.input, 0, len(b.input) - len(text))
			b.greets = false
			break
		}
	}
	if len(b.input) < 16 do return
	r := Bus_Reader{data = b.input[:]}
	order := bus_byte(&r)
	m.kind = Bus_Kind(bus_byte(&r))
	r.at += 2
	length := int(bus_u32(&r))
	m.serial = bus_u32(&r)
	fields := int(bus_u32(&r))
	head := (16 + fields + 7) &~ 7
	// Each message names its byte order. Everyone in the session is on this computer.
	if order != 'l' || length < 0 || fields < 0 || length > BUS_LONGEST || fields > BUS_LONGEST || head + length > BUS_LONGEST {
		close_bus(b)
		return
	}
	if len(b.input) < head + length do return
	r.data = b.input[:16 + fields]
	for r.at < len(r.data) && !r.bad {
		bus_align(&r, 8)
		field := bus_byte(&r)
		switch bus_signature(&r) {
		case "o", "s":
			value := bus_string(&r)
			switch field {
			case 1: m.path = value
			case 2: m.iface = value
			case 3: m.member = value
			case 7: m.sender = value
			}
		case "g":
			value := bus_signature(&r)
			if field == 8 do m.contents = value
		case "u":
			value := bus_u32(&r)
			if field == 5 do m.reply = value
		case:
			r.bad = true
		}
	}
	if r.bad {
		close_bus(b)
		return
	}
	m.body.data = b.input[head:head + length]
	size = head + length
	if m.kind == .Return && m.reply == b.hello {
		b.length = copy(b.name[:], bus_string(&m.body))
	}
	return m, size, true
}

drop_message :: proc(b: ^Bus, size: int) {
	if b.open do remove_range(&b.input, 0, size)
}

// --- Writing --------------------------------------------------

// A message that's being written at the end of `out`
Bus_Writer :: struct {
	bus:         ^Bus,
	start, body: int,
}

// Write the arguments that `contents` names, then end_call.
bus_call :: proc(
	b: ^Bus, dest, path, iface, member: string,
	contents := "", answer := true, kind := Bus_Kind.Call,
	reply: u32 = 0, problem := "",
) -> (w: Bus_Writer) {
	w = {bus = b, start = len(b.out)}
	b.serial += 1
	NO_ANSWER :: 1
	append(&b.out, 'l', u8(kind), answer ? 0 : NO_ANSWER, 1)
	put_u32(&w, 0) // The body's length, once it's known
	put_u32(&w, b.serial)
	put_u32(&w, 0) // The fields' length
	if reply != 0 {
		append(&b.out, 5)
		put_signature(&w, "u")
		put_u32(&w, reply)
	}
	for field in ([?]struct {code: u8, kind, value: string}{
		{1, "o", path}, {2, "s", iface}, {3, "s", member},
		{4, "s", problem}, {6, "s", dest},
	}) {
		if field.value == "" do continue
		put_align(&w, 8)
		append(&b.out, field.code)
		put_signature(&w, field.kind)
		put_string(&w, field.value)
	}
	if contents != "" {
		put_align(&w, 8)
		append(&b.out, 8)
		put_signature(&w, "g")
		put_signature(&w, contents)
	}
	set_u32(&w, 12, u32(len(b.out) - w.start - 16))
	put_align(&w, 8)
	w.body = len(b.out)
	return
}

// Returns the number that the answer will carry.
end_call :: proc(w: ^Bus_Writer) -> u32 {
	set_u32(w, 4, u32(len(w.bus.out) - w.body))
	return w.bus.serial
}

put_align :: proc(w: ^Bus_Writer, size: int) {
	for (len(w.bus.out) - w.start) % size != 0 do append(&w.bus.out, 0)
}

put_u32 :: proc(w: ^Bus_Writer, value: u32) {
	put_align(w, 4)
	bytes := transmute([4]u8)value
	append(&w.bus.out, ..bytes[:])
}

set_u32 :: proc(w: ^Bus_Writer, at: int, value: u32) {
	bytes := transmute([4]u8)value
	copy(w.bus.out[w.start + at:], bytes[:])
}

put_string :: proc(w: ^Bus_Writer, s: string) {
	put_u32(w, u32(len(s)))
	append(&w.bus.out, s)
	append(&w.bus.out, 0)
}

put_signature :: proc(w: ^Bus_Writer, s: string) {
	append(&w.bus.out, u8(len(s)))
	append(&w.bus.out, s)
	append(&w.bus.out, 0)
}

// An array says how many bytes it takes, without the gap before its first item.
Bus_Array :: struct {
	at, first: int,
}

open_array :: proc(w: ^Bus_Writer, item: int) -> Bus_Array {
	put_u32(w, 0)
	at := len(w.bus.out) - w.start - 4
	put_align(w, item)
	return {at, len(w.bus.out)}
}

close_array :: proc(w: ^Bus_Writer, a: Bus_Array) {
	set_u32(w, a.at, u32(len(w.bus.out) - a.first))
}

// An entry of a{sv} up to its value
put_option :: proc(w: ^Bus_Writer, key, kind: string) {
	put_align(w, 8)
	put_string(w, key)
	put_signature(w, kind)
}

// --- Reading --------------------------------------------------

// Past the end, or at anything malformed, it turns bad and gives zeros.
Bus_Reader :: struct {
	data: []u8,
	at:   int,
	bad:  bool,
}

bus_align :: proc(r: ^Bus_Reader, size: int) {
	r.at = (r.at + size - 1) / size * size
	if r.at > len(r.data) do r.bad = true
}

bus_byte :: proc(r: ^Bus_Reader) -> u8 {
	if r.bad || r.at >= len(r.data) {
		r.bad = true
		return 0
	}
	r.at += 1
	return r.data[r.at - 1]
}

bus_u32 :: proc(r: ^Bus_Reader) -> u32 {
	bus_align(r, 4)
	if r.bad || r.at + 4 > len(r.data) {
		r.bad = true
		return 0
	}
	value: u32
	copy(([^]u8)(&value)[:4], r.data[r.at:])
	r.at += 4
	return value
}

bus_string :: proc(r: ^Bus_Reader) -> string {
	return bus_text(r, int(bus_u32(r)))
}

bus_signature :: proc(r: ^Bus_Reader) -> string {
	return bus_text(r, int(bus_byte(r)))
}

@(private = "file")
bus_text :: proc(r: ^Bus_Reader, length: int) -> string {
	if r.bad || length >= len(r.data) - r.at {
		r.bad = true
		return ""
	}
	s := string(r.data[r.at:][:length])
	r.at += length + 1
	return s
}

// Step over one value and give the rest of the signature.
bus_skip :: proc(r: ^Bus_Reader, signature: string, depth := 0) -> string {
	// The specification allows 32 levels of arrays and as many of structures.
	if signature == "" || r.bad || depth > 64 {
		r.bad = true
		return ""
	}
	rest := signature[1:]
	switch signature[0] {
	case 'y':
		bus_byte(r)
	case 'n', 'q':
		bus_align(r, 2)
		r.at += 2
	case 'b', 'i', 'u', 'h':
		bus_u32(r)
	case 'x', 't', 'd':
		bus_align(r, 8)
		r.at += 8
	case 's', 'o':
		bus_string(r)
	case 'g':
		bus_signature(r)
	case 'v':
		bus_skip(r, bus_signature(r), depth + 1)
	case '(', '{':
		bus_align(r, 8)
		for rest != "" && rest[0] != ')' && rest[0] != '}' do rest = bus_skip(r, rest, depth + 1)
		if rest != "" do rest = rest[1:]
	case 'a':
		length := int(bus_u32(r))
		item := rest
		if item == "" {
			r.bad = true
			return ""
		}
		switch item[0] {
		case 'x', 't', 'd', '(', '{': bus_align(r, 8)
		}
		r.at += length
		// Walk over the item's type without any data.
		rest = bus_type_end(item)
	case:
		r.bad = true
	}
	if r.at > len(r.data) do r.bad = true
	return r.bad ? "" : rest
}

// What follows the first complete type
@(private = "file")
bus_type_end :: proc(signature: string) -> string {
	depth := 0
	for c, i in transmute([]u8)signature {
		switch c {
		case 'a': continue
		case '(', '{': depth += 1
		case ')', '}': depth -= 1
		}
		if depth == 0 do return signature[i + 1:]
	}
	return ""
}
