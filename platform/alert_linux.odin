package platform

import "core:strings"

foreign import alert_bus "system:systemd"
foreign alert_bus {
	sd_bus_call_method :: proc(bus: rawptr, dest, path, iface, member: cstring, err: rawptr, reply: ^rawptr, types: cstring, #c_vararg args: ..any) -> i32 ---
}

NOTIFICATIONS :: cstring("org.freedesktop.Notifications")

// Tell the user about a failure when there is no renderer to draw it.
// The desktop keeps the notification after the program exits.
show_error :: proc(_: ^Window, title, text: string) {
	bus: rawptr
	if sd_bus_open_user(&bus) < 0 do return
	defer sd_bus_close_unref(bus)
	head := strings.clone_to_cstring(title, context.temp_allocator)
	body := strings.clone_to_cstring(text, context.temp_allocator)
	critical, never: i32 = 2, 0
	sd_bus_call_method(
		bus,
		NOTIFICATIONS,
		"/org/freedesktop/Notifications",
		NOTIFICATIONS,
		"Notify",
		nil,
		nil,
		"susssasa{sv}i",
		cstring(""),
		u32(0),
		cstring("dialog-error"),
		head,
		body,
		i32(0),
		i32(1),
		cstring("urgency"),
		cstring("y"),
		critical,
		never,
	)
}
