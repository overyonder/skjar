#+private
package platform

import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/linux"

/*
Speaks the X11 protocol over its socket. Requests collect in `out` until they
are flushed. Only a question waits, for its own answer, and keeps the events
that arrive before that.
*/
X11 :: struct {
	sock:            linux.Fd,
	open:            bool,
	out, input:      [dynamic]u8,
	events:          [dynamic]X11_Event,
	next_event:      int,
	sent:            u32, // How many requests, which is how answers name them
	id_base, id_mask, ids: u32,
	longest:         int, // The longest request, in bytes
	root, visual:    u32,
	width, height:   i32,
	true_color:      bool, // Pixels are 0xRRGGBB in 32 bits
	keys:            [2]u8, // The first and the last key code
	image_target, image_context: u32, // The last target of put_image
}

X11_Kind :: enum u8 {
	Error             = 0,
	Reply             = 1,
	Key_Press         = 2,
	Key_Release       = 3,
	Button_Press      = 4,
	Button_Release    = 5,
	Motion            = 6,
	Enter             = 7,
	Leave             = 8,
	Focus_In          = 9,
	Focus_Out         = 10,
	Expose            = 12,
	Destroy           = 17,
	Unmap             = 18,
	Map               = 19,
	Configure         = 22,
	Property          = 28,
	Selection_Clear   = 29,
	Selection_Request = 30,
	Selection         = 31,
	Message           = 33,
	Generic           = 35,
}

X11_Head      :: struct {
	kind:     X11_Kind, // The high bit is set if another program sent it
	detail:   u8,
	sequence: u16,
}
// Keys, buttons, motion and crossings
X11_Pointer   :: struct {
	using head:          X11_Head,
	time:                u32,
	root, window, child: u32,
	root_x, root_y, x, y: i16,
	state:               u16,
}
X11_Focus     :: struct {
	using head: X11_Head,
	window:     u32,
}
X11_Configure :: struct {
	using head:           X11_Head,
	event, window, above: u32,
	x, y:                 i16,
	width, height:        u16,
}
X11_Property  :: struct {
	using head:         X11_Head,
	window, atom, time: u32,
	deleted:            b8,
}
X11_Selection :: struct {
	using head:                        X11_Head,
	time:                              u32,
	requestor, name, target, property: u32,
}
X11_Request   :: struct {
	using head:                               X11_Head,
	time:                                     u32,
	owner, requestor, name, target, property: u32,
}
X11_Message   :: struct {
	using head: X11_Head,
	window:     u32,
	type:       u32,
	data:       [5]u32,
}
X11_Event     :: struct #raw_union {
	using head: X11_Head,
	pointer:    X11_Pointer,
	focus:      X11_Focus,
	configure:  X11_Configure,
	property:   X11_Property,
	selection:  X11_Selection,
	request:    X11_Request,
	message:    X11_Message,
	words:      [8]u32,
	bytes:      [32]u8,
}
#assert(size_of(X11_Event) == 32)
#assert(offset_of(X11_Pointer, state) == 28)

// --- Connection -----------------------------------------------

open_x11_display :: proc(d: ^X11) -> bool {
	temp := context.temp_allocator
	name := os.get_env("DISPLAY", temp)
	colon := strings.last_index_byte(name, ':')
	if colon < 0 do return false
	host, rest := name[:colon], name[colon + 1:]
	if strings.has_prefix(host, "unix") do host = ""
	number, _, screen := strings.partition(rest, ".")
	display, ok := strconv.parse_int(number, 10)
	if !ok || display < 0 do return false
	wanted, _ := strconv.parse_int(screen, 10)
	// Another computer's cookie can have the same number. Ours comes first.
	for cookie in x11_cookies(host, number) {
		sock := connect_x11_socket(host, display) or_return
		if greet_x11(d, sock, cookie, wanted) do return true
	}
	return false
}

@(private = "file")
connect_x11_socket :: proc(host: string, display: int) -> (sock: linux.Fd, ok: bool) {
	if host != "" {
		// Over SSH it's this computer. Looking up another's name isn't for us.
		address := net.parse_address(host == "localhost" ? "127.0.0.1" : host)
		tcp, problem := net.dial_tcp(net.Endpoint{address, 6000 + display})
		if problem != nil && host == "localhost" do tcp, problem = net.dial_tcp(net.Endpoint{net.IP6_Loopback, 6000 + display})
		return linux.Fd(tcp), problem == nil
	}
	fd, issue := linux.socket(.UNIX, .STREAM, {.CLOEXEC}, {})
	if issue != .NONE do return
	buf: [64]u8
	path := write_text(buf[:], "/tmp/.X11-unix/X", display)
	if connect_local(fd, path, false) || connect_local(fd, path, true) do return fd, true
	linux.close(fd)
	return
}

// The cookies for this display, and none at all last
@(private = "file")
x11_cookies :: proc(host, display: string) -> [][]u8 {
	context.allocator = context.temp_allocator
	path := os.get_env("XAUTHORITY", context.temp_allocator)
	if path == "" do path = strings.concatenate({os.get_env("HOME", context.temp_allocator), "/.Xauthority"})
	ours, others: [dynamic][]u8
	file, problem := os.read_entire_file(path, context.temp_allocator)
	name := host
	if name == "" || name == "localhost" {
		@(static) uts: linux.UTS_Name
		if linux.uname(&uts) == .NONE do name = string(cstring(&uts.nodename[0]))
	}
	for at := 0; problem == nil && at + 2 <= len(file); {
		family := int(file[at]) << 8 | int(file[at + 1])
		at += 2
		parts: [4][]u8 // Address, display, kind and cookie
		for &part in parts {
			if at + 2 > len(file) do break
			size := int(file[at]) << 8 | int(file[at + 1])
			at += 2
			if at + size > len(file) do break
			part = file[at:][:size]
			at += size
		}
		if string(parts[2]) != COOKIE || len(parts[1]) > 0 && string(parts[1]) != display do continue
		ANY :: 0xffff
		if family == ANY || string(parts[0]) == name do append(&ours, parts[3])
		else do append(&others, parts[3])
	}
	append(&ours, ..others[:])
	append(&ours, []u8{})
	return ours[:]
}

@(private = "file")
COOKIE :: "MIT-MAGIC-COOKIE-1"

@(private = "file")
greet_x11 :: proc(d: ^X11, sock: linux.Fd, cookie: []u8, screen: int) -> (ok: bool) {
	d^ = {
		sock = sock,
		open = true,
	}
	d.out.allocator, d.input.allocator, d.events.allocator = context.allocator, context.allocator, context.allocator
	defer if !ok do close_x11_display(d)
	kind := cookie == nil || len(cookie) == 0 ? "" : COOKIE
	append(&d.out, 'l', 0, 11, 0, 0, 0, u8(len(kind)), 0, u8(len(cookie)), 0, 0, 0)
	append(&d.out, kind)
	pad_x11(d)
	append(&d.out, ..cookie)
	pad_x11(d)
	head := take_x11(d, 8) or_return
	ACCEPTED :: 1
	if head[0] != ACCEPTED do return
	size := int(head[6]) | int(head[7]) << 8
	r := Bus_Reader{data = take_x11(d, size * 4) or_return}

	bus_u32(&r) // The server's own version
	d.id_base, d.id_mask = bus_u32(&r), bus_u32(&r)
	bus_u32(&r)
	vendor := int(x11_u16(&r))
	d.longest = int(x11_u16(&r)) * 4
	screens, formats, order := int(bus_byte(&r)), int(bus_byte(&r)), bus_byte(&r)
	r.at += 3
	d.keys = {bus_byte(&r), bus_byte(&r)}
	r.at += 4 + (vendor + 3) &~ 3
	bits := 0
	for _ in 0 ..< formats {
		depth, size := bus_byte(&r), bus_byte(&r)
		if depth == 24 do bits = int(size)
		r.at += 6
	}
	for i in 0 ..< screens {
		root := bus_u32(&r)
		r.at += 16
		width, height := x11_u16(&r), x11_u16(&r)
		r.at += 8
		visual := bus_u32(&r)
		r.at += 2
		root_depth, depths := bus_byte(&r), int(bus_byte(&r))
		plain := false
		for _ in 0 ..< depths {
			depth := bus_byte(&r)
			r.at += 1
			visuals := int(x11_u16(&r))
			r.at += 4
			for _ in 0 ..< visuals {
				id := bus_u32(&r)
				r.at += 4
				red, green, blue := bus_u32(&r), bus_u32(&r), bus_u32(&r)
				r.at += 4
				if id == visual do plain = depth == 24 && red == 0xff0000 && green == 0xff00 && blue == 0xff
			}
		}
		if i == 0 || i == screen {
			d.root, d.visual, d.width, d.height = root, visual, i32(width), i32(height)
			d.true_color = plain && root_depth == 24 && bits == 32 && order == 0
		}
	}
	return !r.bad && screens > 0
}

close_x11_display :: proc(d: ^X11) {
	if d.open && flush_x11(d) do linux.close(d.sock)
	delete(d.out)
	delete(d.input)
	delete(d.events)
	d^ = {}
}

x11_u16 :: proc(r: ^Bus_Reader) -> u16 {
	return u16(bus_byte(r)) | u16(bus_byte(r)) << 8
}

// Numbers for windows and such. We make fewer than there are.
new_x11_id :: proc(d: ^X11) -> u32 {
	d.ids += 1
	return d.id_base | d.ids & d.id_mask
}

// --- Requests -------------------------------------------------

// A request, whose length grows with what's added until the next one
x11_send :: proc(d: ^X11, op: u8, data: u8 = 0, words: ..u32) {
	if len(d.out) > 1 << 16 do flush_x11(d)
	d.sent += 1
	size := u16(1 + len(words))
	append(&d.out, op, data, u8(size), u8(size >> 8))
	for word in words do append_x11(d, word)
}

@(private = "file")
append_x11 :: proc(d: ^X11, word: u32) {
	bytes := transmute([4]u8)word
	append(&d.out, ..bytes[:])
}

@(private = "file")
pad_x11 :: proc(d: ^X11) {
	for len(d.out) % 4 != 0 do append(&d.out, 0)
}

// The same with bytes at the end
x11_send_bytes :: proc(d: ^X11, op, data: u8, words: []u32, bytes: []u8) {
	size := 1 + len(words) + (len(bytes) + 3) / 4
	if size > 0xffff do return
	x11_send(d, op, data, ..words)
	at := len(d.out) - 4 * len(words) - 2
	d.out[at], d.out[at + 1] = u8(size), u8(size >> 8)
	append(&d.out, ..bytes)
	pad_x11(d)
}

two :: proc(low, high: $T) -> u32 {
	return u32(u16(low)) | u32(u16(high)) << 16
}

flush_x11 :: proc(d: ^X11) -> bool {
	for start := 0; d.open && start < len(d.out); {
		n, problem := linux.send(d.sock, d.out[start:], {.NOSIGNAL})
		if problem == .EINTR do continue
		if problem != .NONE || n <= 0 do lose_x11(d)
		start += n
	}
	clear(&d.out)
	return d.open
}

@(private = "file")
lose_x11 :: proc(d: ^X11) {
	say("Lost the connection to the X server.")
	linux.close(d.sock)
	d.open = false
}

// --- Answers and events ---------------------------------------

// Read at least one byte if it may wait, or what is there.
@(private = "file")
read_x11 :: proc(d: ^X11, wait: bool) -> bool {
	for d.open {
		used := len(d.input)
		resize(&d.input, used + 16384)
		n, problem := linux.recv(d.sock, d.input[used:], wait ? {} : {.DONTWAIT})
		resize(&d.input, used + max(0, n))
		if problem == .EINTR do continue
		if problem == .EAGAIN do return true
		if problem != .NONE || n <= 0 {
			lose_x11(d)
			return false
		}
		if wait || n < 16384 do return true
	}
	return false
}

@(private = "file")
take_x11 :: proc(d: ^X11, size: int) -> (bytes: []u8, ok: bool) {
	flush_x11(d)
	for len(d.input) < size do if !read_x11(d, true) do return
	bytes = make([]u8, size, context.temp_allocator)
	copy(bytes, d.input[:size])
	remove_range(&d.input, 0, size)
	return bytes, true
}

// Sort what has been read. It stops after the answer to `question`.
@(private = "file")
sort_x11 :: proc(d: ^X11, question: u32) -> (reply: []u8, answered: bool) {
	at := 0
	defer remove_range(&d.input, 0, at)
	for len(d.input) - at >= 32 {
		e: X11_Event
		copy(e.bytes[:], d.input[at:][:32])
		size := 32
		if e.kind == .Reply || u8(e.kind) & 0x7f == u8(X11_Kind.Generic) do size += int(e.words[1]) * 4
		if len(d.input) - at < size do return
		message := d.input[at:][:size]
		at += size
		#partial switch e.kind {
		case .Error:
			if question != 0 && e.sequence == u16(question) do return nil, true
			say("The X server refused request", int(message[10]), x11_minor(message), "with error", int(e.detail))
		case .Reply:
			if question == 0 || e.sequence != u16(question) do continue
			reply = make([]u8, size, context.temp_allocator)
			copy(reply, message)
			return reply, true
		case:
			append(&d.events, e)
		}
	}
	return
}

@(private = "file")
x11_minor :: proc(error: []u8) -> int {
	return int(error[8]) | int(error[9]) << 8
}

// The answer to the request with this number, or to the last one. Ask for
// several in the order that they were sent.
x11_answer :: proc(d: ^X11, question: u32 = 0) -> (r: Bus_Reader, ok: bool) {
	wanted := question != 0 ? question : d.sent
	flush_x11(d)
	for d.open {
		if reply, answered := sort_x11(d, wanted); answered {
			r.data = reply
			r.at = min(8, len(reply))
			return r, reply != nil
		}
		if !read_x11(d, true) do break
	}
	return
}

// The next event that has already arrived
next_x11_event :: proc(d: ^X11) -> (e: X11_Event, ok: bool) {
	if d.next_event >= len(d.events) {
		clear(&d.events)
		d.next_event = 0
		flush_x11(d)
		if !read_x11(d, false) do return
		sort_x11(d, 0)
		if len(d.events) == 0 do return
	}
	d.next_event += 1
	return d.events[d.next_event - 1], true
}

x11_pending :: proc(d: ^X11) -> bool {
	return d.next_event < len(d.events) || !d.open
}

// --- The requests that several places need --------------------

XA_ATOM            :: 4
XA_CARDINAL        :: 6
XA_STRING          :: 31
XA_WM_HINTS        :: 35
XA_WM_NAME         :: 39
XA_WM_NORMAL_HINTS :: 40
XA_WM_SIZE_HINTS   :: 41
XA_WM_CLASS        :: 67

x11_atoms :: proc(d: ^X11, names: []string, atoms: []u32) -> bool {
	first := d.sent + 1
	INTERN_ATOM :: 16
	for name in names do x11_send_bytes(d, INTERN_ATOM, 0, {u32(len(name))}, transmute([]u8)name)
	for &atom, i in atoms {
		r := x11_answer(d, first + u32(i)) or_return
		atom = bus_u32(&r)
	}
	return true
}

x11_atom :: proc(d: ^X11, name: string) -> u32 {
	atom: [1]u32
	x11_atoms(d, {name}, atom[:])
	return atom[0]
}

// As many requests as the server's limit makes necessary. The other side
// reads the property once all of it is there.
change_property :: proc(d: ^X11, window, property, type: u32, bytes: []u8) {
	CHANGE_PROPERTY, REPLACE, APPEND :: 18, 0, 2
	mode, rest := u8(REPLACE), bytes
	most := (d.longest - 24) &~ 3
	for {
		part := rest[:min(len(rest), most)]
		x11_send_bytes(d, CHANGE_PROPERTY, mode, {window, property, type, 8, u32(len(part))}, part)
		rest = rest[len(part):]
		mode = APPEND
		if len(rest) == 0 do break
	}
}

change_property_words :: proc(d: ^X11, window, property, type: u32, words: ..u32) {
	CHANGE_PROPERTY :: 18
	bytes := ([^]u8)(raw_data(words))[:len(words) * 4]
	x11_send_bytes(d, CHANGE_PROPERTY, 0, {window, property, type, 32, u32(len(words))}, bytes)
}

delete_property :: proc(d: ^X11, window, property: u32) {
	DELETE_PROPERTY :: 19
	x11_send(d, DELETE_PROPERTY, 0, window, property)
}

Property :: struct {
	type:   u32,
	format: int, // Bits in each item
	bytes:  []u8,
	left:   int, // How many bytes there are after these
}

get_property :: proc(d: ^X11, window, property: u32, most: int, remove := false) -> (p: Property, ok: bool) {
	GET_PROPERTY, ANY :: 20, 0
	x11_send(d, GET_PROPERTY, u8(remove), window, property, ANY, 0, u32(most / 4))
	r := x11_answer(d) or_return
	p.format = int(r.data[1])
	p.type = bus_u32(&r)
	p.left = int(bus_u32(&r))
	size := int(bus_u32(&r)) * p.format / 8
	if 32 + size > len(r.data) do return
	p.bytes = r.data[32:][:size]
	return p, true
}

property_words :: proc(p: Property) -> []u32 {
	return p.format == 32 ? ([^]u32)(raw_data(p.bytes))[:len(p.bytes) / 4] : nil
}

// Tell a window something. `mask` says who else may hear it, if anybody.
send_message :: proc(d: ^X11, to, mask, window, type: u32, data: [5]u32) {
	e := X11_Event{message = {window = window, type = type, data = data}}
	e.kind, e.detail = .Message, 32
	send_event(d, to, mask, &e)
}

send_event :: proc(d: ^X11, to, mask: u32, e: ^X11_Event) {
	SEND_EVENT :: 25
	x11_send_bytes(d, SEND_EVENT, 0, {to, mask}, e.bytes[:])
}

x11_extension :: proc(d: ^X11, name: string) -> (op, first_event: u8, ok: bool) {
	QUERY_EXTENSION :: 98
	x11_send_bytes(d, QUERY_EXTENSION, 0, {u32(len(name))}, transmute([]u8)name)
	r := x11_answer(d) or_return
	ok = bus_byte(&r) != 0
	return bus_byte(&r), bus_byte(&r), ok
}

// Row by row in as few requests as the server's limit allows
put_image :: proc(d: ^X11, target: u32, pixels: []u32, w, h: int) {
	bytes := ([^]u8)(raw_data(pixels))[:len(pixels) * 4]
	put_image_rows(d, target, bytes, w, 0, h)
}

put_image_rows :: proc(d: ^X11, target: u32, pixels: []u8, w, y0, y1: int) {
	CREATE_GC, FREE_GC, PUT_IMAGE, WHOLE_PIXELS :: 55, 60, 72, 2
	if w <= 0 || y0 >= y1 do return
	if d.image_target != target {
		if d.image_context != 0 do x11_send(d, FREE_GC, 0, d.image_context)
		d.image_target, d.image_context = target, new_x11_id(d)
		x11_send(d, CREATE_GC, 0, d.image_context, target, 0)
	}
	rows := max(1, (d.longest - 24) / (w * 4))
	for y := y0; y < y1; y += rows {
		n := min(rows, y1 - y)
		bytes := pixels[y * w * 4:][:n * w * 4]
		x11_send_bytes(d, PUT_IMAGE, WHOLE_PIXELS, {target, d.image_context, two(w, n), two(0, y), 24 << 8}, bytes)
	}
}
