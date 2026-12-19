package platform

import "core:encoding/uuid"
import "core:fmt"
import "core:net"
import "core:strings"

// Use the desktop's own file chooser on the same session bus
// as the colour scheme. Replies wake the normal display poll.
File_Chooser :: struct {
	window:           ^Window,
	response, method: rawptr,
	request:          [256]u8,
	uri:              [3 * 4096 + 32]u8,
	length:           int,
	issue:            string,
	done:             bool,
}

CHOOSER    :: cstring("org.freedesktop.portal.FileChooser")
REQUEST    :: cstring("org.freedesktop.portal.Request")
NO_CHOOSER :: "Cannot open the system picker. Enter a path instead."

foreign import chooser_bus "system:systemd"
foreign chooser_bus {
	sd_bus_is_ready                :: proc(bus: rawptr) -> i32 ---
	sd_bus_get_unique_name         :: proc(bus: rawptr, name: ^cstring) -> i32 ---
	sd_bus_slot_unref              :: proc(slot: rawptr) -> rawptr ---
	sd_bus_message_unref           :: proc(msg: rawptr) -> rawptr ---
	sd_bus_message_new_method_call :: proc(bus: rawptr, msg: ^rawptr, dest, path, iface, member: cstring) -> i32 ---
	sd_bus_message_append          :: proc(msg: rawptr, types: cstring, #c_vararg args: ..any) -> i32 ---
	sd_bus_message_append_array    :: proc(msg: rawptr, kind: u8, data: rawptr, size: uint) -> i32 ---
	sd_bus_message_open_container  :: proc(msg: rawptr, kind: u8, contents: cstring) -> i32 ---
	sd_bus_message_close_container :: proc(msg: rawptr) -> i32 ---
	sd_bus_message_exit_container  :: proc(msg: rawptr) -> i32 ---
	sd_bus_message_skip            :: proc(msg: rawptr, types: cstring) -> i32 ---
	sd_bus_call_async              :: proc(bus: rawptr, slot: ^rawptr, msg: rawptr, callback: Portal_Handler, data: rawptr, usec: u64) -> i32 ---
}

chooser_result :: proc "c" (msg, data, err: rawptr) -> i32 {
	p := (^File_Chooser)(data)
	if p.done do return 0
	p.window.needs_redraw = true
	p.done, p.issue = true, NO_CHOOSER
	code: u32
	if sd_bus_message_read_basic(msg, 'u', &code) <= 0 do return 0
	if code == 1 do p.issue = "" // Cancel keeps the draft.
	if code != 0 do return 0
	if sd_bus_message_enter_container(msg, 'a', "{sv}") <= 0 do return 0
	for sd_bus_message_enter_container(msg, 'e', "sv") > 0 {
		key: cstring
		if sd_bus_message_read_basic(msg, 's', &key) <= 0 do break
		if string(key) == "uris" {
			value: cstring
			if sd_bus_message_enter_container(msg, 'v', "as") <=
				   0 ||
			   sd_bus_message_enter_container(msg, 'a', "s") <=
				   0 ||
			   sd_bus_message_read_basic(msg, 's', &value) <=
				   0 {
				break
			}
			if len(value) > len(p.uri) {
				p.issue = "The selected path is too long."
				break
			}
			p.length = copy(p.uri[:], string(value))
			p.issue = ""
			break
		}
		if sd_bus_message_skip(msg, "v") <= 0 ||
		   sd_bus_message_exit_container(msg) < 0 {
			break
		}
	}
	return 0
}

chooser_opened :: proc "c" (msg, data, err: rawptr) -> i32 {
	p := (^File_Chooser)(data)
	if p.done do return 0
	handle: cstring
	if sd_bus_message_is_method_error(msg, nil) <= 0 &&
	   sd_bus_message_read_basic(msg, 'o', &handle) > 0 &&
	   string(handle) == string(cstring(&p.request[0])) {
		return 0
	}
	p.done, p.issue = true, NO_CHOOSER
	p.window.needs_redraw = true
	return 0
}

close_chooser :: proc(p: ^File_Chooser) {
	if p.window == nil do return
	bus := p.window.appearance.bus
	if bus != nil && !p.done && p.method != nil {
		sd_bus_call_method_async(
			bus,
			nil,
			PORTAL,
			cstring(&p.request[0]),
			REQUEST,
			"Close",
			nil,
			nil,
			"",
		)
	}
	sd_bus_slot_unref(p.response)
	sd_bus_slot_unref(p.method)
	p^ = {}
}

// Match the exact request before calling the portal. A fast reply
// may already be queued when the method returns its handle.
open_chooser :: proc(
	p: ^File_Chooser,
	win: ^Window,
	dir: string,
	mode: Chooser_Mode,
	suggested := "",
) -> (
	issue: string,
) {
	close_chooser(p)
	if strings.contains_any(dir, "\x00\r\n") || strings.contains_any(suggested, "/\\\x00\r\n") do return "Enter a valid file name."
	bus := win.appearance.bus
	name: cstring
	if bus == nil ||
	   sd_bus_is_ready(bus) <= 0 ||
	   sd_bus_get_unique_name(bus, &name) < 0 {
		return NO_CHOOSER
	}
	p.window = win
	defer if issue != "" do close_chooser(p)
	context.allocator = context.temp_allocator
	sender, _ := strings.replace_all(string(name)[1:], ".", "_")
	token: [36]u8
	uuid.to_string(uuid.generate_v4(), token[:])
	for &c in token do if c == '-' do c = '_'
	id := strings.clone_to_cstring(
		fmt.tprintf("file_%s", string(token[:])),
	)
	target := fmt.tprintf(
		"/org/freedesktop/portal/desktop/request/%s/%s",
		sender,
		id,
	)
	if len(target) >= len(p.request) do return NO_CHOOSER
	copy(p.request[:], target)
	save := mode == .Save_File
	title :=
		save ? cstring("Save as") : mode == .Open_Folder ? cstring("Choose a folder") : cstring("Choose a file")
	msg: rawptr
	if sd_bus_message_new_method_call(
		   bus,
		   &msg,
		   PORTAL,
		   PORTAL_PATH,
		   CHOOSER,
		   save ? cstring("SaveFile") : cstring("OpenFile"),
	   ) <
	   0 {
		return NO_CHOOSER
	}
	defer sd_bus_message_unref(msg)
	parent := cstring("")
	parent_buf: [32]u8
	if win.native.x11.display != nil {
		fmt.bprintf(
			parent_buf[:],
			"x11:%x",
			uint(win.native.x11.window),
		)
		parent = cast(cstring)&parent_buf[0]
	}
	if sd_bus_message_append(msg, "ss", parent, title) < 0 ||
	   sd_bus_message_open_container(msg, 'a', "{sv}") < 0 ||
	   sd_bus_message_append(
		   msg,
		   "{sv}",
		   cstring("handle_token"),
		   cstring("s"),
		   id,
	   ) <
		   0 {
		return NO_CHOOSER
	}
	if save {
		if suggested != "" && sd_bus_message_append(msg, "{sv}", cstring("current_name"), cstring("s"), strings.clone_to_cstring(suggested)) < 0 do return NO_CHOOSER
	} else if mode == .Open_Folder {
		if sd_bus_message_append(msg, "{sv}", cstring("directory"), cstring("b"), i32(1)) < 0 do return NO_CHOOSER
	}
	if dir != "" {
		bytes := strings.clone_to_cstring(dir)
		if sd_bus_message_open_container(msg, 'e', "sv") < 0 ||
		   sd_bus_message_append(
			   msg,
			   "s",
			   cstring("current_folder"),
		   ) <
			   0 ||
		   sd_bus_message_open_container(msg, 'v', "ay") < 0 ||
		   sd_bus_message_append_array(
			   msg,
			   'y',
			   rawptr(bytes),
			   uint(len(dir) + 1),
		   ) <
			   0 ||
		   sd_bus_message_close_container(msg) < 0 ||
		   sd_bus_message_close_container(msg) < 0 {
			return NO_CHOOSER
		}
	}
	if sd_bus_message_close_container(msg) < 0 ||
	   sd_bus_match_signal_async(
		   bus,
		   &p.response,
		   PORTAL,
		   cstring(&p.request[0]),
		   REQUEST,
		   "Response",
		   chooser_result,
		   nil,
		   p,
	   ) <
		   0 ||
	   sd_bus_call_async(
		   bus,
		   &p.method,
		   msg,
		   chooser_opened,
		   p,
		   0,
	   ) <
		   0 {
		return NO_CHOOSER
	}
	process_appearance(win)
	return ""
}

// Only paths accessible on this host belong in a local source.
finish_chooser :: proc(
	p: ^File_Chooser,
) -> (
	done: bool,
	file, issue: string,
) {
	if p.window == nil do return
	if !p.done && p.window.appearance.bus != nil do return
	defer close_chooser(p)
	if !p.done do return true, "", NO_CHOOSER
	if p.issue != "" || p.length == 0 do return true, "", p.issue
	uri := string(p.uri[:p.length])
	unusable :: "Choose a local file or a mounted folder."
	if !strings.has_prefix(uri, "file://") do return true, "", unusable
	value := uri[len("file://"):]
	if strings.has_prefix(value, "localhost/") {
		value = value[len("localhost"):]
	}
	if len(value) == 0 || value[0] != '/' do return true, "", unusable
	path, ok := net.percent_decode(
		value,
		context.temp_allocator,
	)
	if !ok || strings.contains_any(path, "\x00\r\n") do return true, "", unusable
	return true, path, ""
}
