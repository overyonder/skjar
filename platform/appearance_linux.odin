package platform

import "core:sys/linux"

// Subscribe and read on the same connection. Both requests are
// asynchronous. The display poll wakes for a change, even when idle.
Appearance :: struct {
	bus:    rawptr,
	fd:     linux.Poll_Fd,
	scheme: enum u32 {
		Default,
		Dark,
		Light,
	},
}

Portal_Handler :: #type proc "c" (msg, data, err: rawptr) -> i32

foreign import systemd "system:systemd"
foreign systemd {
	sd_bus_open_user               :: proc(bus: ^rawptr) -> i32 ---
	sd_bus_close_unref             :: proc(bus: rawptr) -> rawptr ---
	sd_bus_get_fd                  :: proc(bus: rawptr) -> i32 ---
	sd_bus_get_events              :: proc(bus: rawptr) -> i32 ---
	sd_bus_process                 :: proc(bus, message: rawptr) -> i32 ---
	sd_bus_match_signal_async      :: proc(bus, slot: rawptr, sender, path, iface, member: cstring, callback, ready: Portal_Handler, data: rawptr) -> i32 ---
	sd_bus_call_method_async       :: proc(bus, slot: rawptr, dest, path, iface, member: cstring, callback: Portal_Handler, data: rawptr, types: cstring, #c_vararg args: ..any) -> i32 ---
	sd_bus_message_is_method_error :: proc(msg: rawptr, name: cstring) -> i32 ---
	sd_bus_message_read_basic      :: proc(msg: rawptr, kind: u8, value: rawptr) -> i32 ---
	sd_bus_message_peek_type       :: proc(msg: rawptr, kind: ^u8, contents: ^cstring) -> i32 ---
	sd_bus_message_enter_container :: proc(msg: rawptr, kind: u8, contents: cstring) -> i32 ---
}

PORTAL          :: cstring("org.freedesktop.portal.Desktop")
PORTAL_PATH     :: cstring("/org/freedesktop/portal/desktop")
PORTAL_SETTINGS :: cstring("org.freedesktop.portal.Settings")
APPEARANCE_NS   :: cstring("org.freedesktop.appearance")
SCHEME_KEY      :: cstring("color-scheme")

read_scheme :: proc "contextless" (msg, data: rawptr) -> i32 {
	// Version 1 wrapped the setting in a second variant.
	kind: u8
	contents: cstring
	if sd_bus_message_peek_type(msg, &kind, &contents) <= 0 || kind != 'v' do return 0
	if string(contents) == "v" && sd_bus_message_enter_container(msg, 'v', "v") <= 0 do return 0
	if sd_bus_message_enter_container(msg, 'v', "u") <= 0 do return 0
	value: u32
	if sd_bus_message_read_basic(msg, 'u', &value) <= 0 do return 0
	win := (^Window)(data)
	if value > 2 do value = 0
	if u32(win.appearance.scheme) != value {
		win.appearance.scheme = auto_cast value
		win.needs_redraw = true
	}
	return 0
}

appearance_changed :: proc "c" (msg, data, err: rawptr) -> i32 {
	ns, key: cstring
	if sd_bus_message_read_basic(msg, 's', &ns) <= 0 || sd_bus_message_read_basic(msg, 's', &key) <= 0 do return 0
	if string(ns) != string(APPEARANCE_NS) || string(key) != string(SCHEME_KEY) do return 0
	return read_scheme(msg, data)
}

appearance_read :: proc "c" (msg, data, err: rawptr) -> i32 {
	if sd_bus_message_is_method_error(
		   msg,
		   "org.freedesktop.DBus.Error.UnknownMethod",
	   ) >
	   0 {
		bus := (^Window)(data).appearance.bus
		sd_bus_call_method_async(
			bus,
			nil,
			PORTAL,
			PORTAL_PATH,
			PORTAL_SETTINGS,
			"Read",
			appearance_legacy,
			data,
			"ss",
			APPEARANCE_NS,
			SCHEME_KEY,
		)
		return 0
	}
	return read_scheme(msg, data)
}

appearance_legacy :: proc "c" (msg, data, err: rawptr) -> i32 {
	return read_scheme(msg, data)
}

watch_appearance :: proc(win: ^Window) {
	if sd_bus_open_user(&win.appearance.bus) < 0 do return
	bus := win.appearance.bus
	if sd_bus_match_signal_async(
		   bus,
		   nil,
		   PORTAL,
		   PORTAL_PATH,
		   PORTAL_SETTINGS,
		   "SettingChanged",
		   appearance_changed,
		   nil,
		   win,
	   ) <
		   0 ||
	   sd_bus_call_method_async(
		   bus,
		   nil,
		   PORTAL,
		   PORTAL_PATH,
		   PORTAL_SETTINGS,
		   "ReadOne",
		   appearance_read,
		   win,
		   "ss",
		   APPEARANCE_NS,
		   SCHEME_KEY,
	   ) <
		   0 {
		stop_appearance(win)
		return
	}
	process_appearance(win)
}

process_appearance :: proc(win: ^Window) {
	a := &win.appearance
	for {
		rc := sd_bus_process(a.bus, nil)
		if rc < 0 {
			stop_appearance(win)
			return
		}
		if rc == 0 do break
	}
	fd, events := sd_bus_get_fd(a.bus), sd_bus_get_events(a.bus)
	if fd < 0 || events < 0 {
		stop_appearance(win)
		return
	}
	a.fd = {
		fd = linux.Fd(fd),
	}
	if events & 1 != 0 do a.fd.events += {.IN}
	if events & 4 != 0 do a.fd.events += {.OUT}
}

stop_appearance :: proc(win: ^Window) {
	if win.appearance.bus != nil do win.appearance.bus = sd_bus_close_unref(win.appearance.bus)
}
