package platform

import "core:sys/linux"
import "core:time"

NOTIFICATIONS :: "org.freedesktop.Notifications"

// Tell the user about a failure when there is no renderer to draw it.
// The desktop keeps the notification after the program exits.
show_error :: proc(_: ^Window, title, text: string) {
	b: Bus
	if !open_bus(&b) do return
	defer close_bus(&b)
	w := bus_call(&b, NOTIFICATIONS, "/org/freedesktop/Notifications", NOTIFICATIONS, "Notify", "susssasa{sv}i")
	put_string(&w, "")
	put_u32(&w, 0)
	put_string(&w, "dialog-error")
	put_string(&w, title)
	put_string(&w, text)
	close_array(&w, open_array(&w, 4))
	hints := open_array(&w, 8)
	CRITICAL :: 2
	put_option(&w, "urgency", "y")
	append(&b.out, CRITICAL)
	close_array(&w, hints)
	put_u32(&w, 0) // Stays until it's dismissed
	sent := end_call(&w)
	// The program may end right after this, and the message with it.
	start := time.tick_now()
	for flush_bus(&b) {
		for {
			m, size := next_message(&b) or_break
			if m.reply == sent do return
			drop_message(&b, size)
		}
		left := 5 * time.Second - time.tick_since(start)
		if left <= 0 do return
		fds := [1]linux.Poll_Fd{bus_events(&b)}
		if _, problem := linux.poll(fds[:], i32(left / time.Millisecond)); problem != .NONE && problem != .EINTR do return
		fill_bus(&b)
	}
}
