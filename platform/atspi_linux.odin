#+private
package platform

import "../headless"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"

// AT-SPI 2 over the desktop accessibility bus. Application
// and window own the visible controls and reading order.
REGISTRY :: "org.a11y.atspi.Registry"
BASE :: "/org/a11y/atspi/accessible/"
ROOT :: BASE + "root"
ACCESSIBLE :: "org.a11y.atspi.Accessible"
APPLICATION :: "org.a11y.atspi.Application"
COMPONENT :: "org.a11y.atspi.Component"
ACTION :: "org.a11y.atspi.Action"
VALUE :: "org.a11y.atspi.Value"
TEXT :: "org.a11y.atspi.Text"
CACHE :: "org.a11y.atspi.Cache"
CACHE_PATH :: "/org/a11y/atspi/cache"
ITEM_SIGNATURE :: "((so)(so)(so)iiassusau)"

spi_role := [headless.Role]struct {id: u32, name: string}{
	.Application = {75, "application"}, .Window = {23, "frame"},
	.Text = {29, "label"}, .Button = {43, "push button"},
	.Check = {7, "check box"}, .Radio = {44, "radio button"},
	.Tab = {37, "page tab"}, .Link = {88, "link"},
	.Search = {79, "entry"}, .Field = {79, "entry"},
	.Password = {40, "password text"}, .Slider = {51, "slider"},
	.Progress = {42, "progress bar"}, .Image = {27, "image"},
}

access_path :: proc(i: int, buf: []u8, serial := u64(0)) -> string {
	if i < 0 do return "/org/a11y/atspi/null"
	if i == 0 do return ROOT
	if i == 1 do return BASE+"1"
	return write_text(buf, BASE, i, "_", int(serial))
}

put_ref :: proc(w: ^Bus_Writer, i: int, serial := u64(0)) {
	b := w.bus
	put_align(w, 8)
	put_string(w, i < 0 ? "" : string(b.name[:b.length]))
	buf: [64]u8
	put_string(w, access_path(i, buf[:], serial))
}

put_parent :: proc(w: ^Bus_Writer, a: ^Access_Bus, i: int) {
	if i > 0 {
		put_ref(w, min(i-1, 1))
	} else {
		put_align(w, 8)
		put_string(w, a.named == 0 ? REGISTRY : string(a.registry[:a.named]))
		put_string(w, ROOT)
	}
}

child_count :: proc(s: ^headless.Scene, i: int) -> int {
	if i == 0 do return 1
	if i == 1 do return len(s.items)-2
	return 0
}

editable :: proc(n: headless.Accessible) -> bool {
	return n.role == .Field || n.role == .Search
}

put_interfaces :: proc(w: ^Bus_Writer, n: headless.Accessible) {
	a := open_array(w, 4)
	put_string(w, ACCESSIBLE)
	put_string(w, COMPONENT)
	if n.role == .Application do put_string(w, APPLICATION)
	if headless.readable_action(n) do put_string(w, ACTION)
	if editable(n) || n.role == .Text do put_string(w, TEXT)
	if n.role == .Slider || n.role == .Progress do put_string(w, VALUE)
	close_array(w, a)
}

put_state :: proc(w: ^Bus_Writer, win: ^Window, i: int) {
	s := &win.reader.public
	n := s.items[i]
	states: u64 = (1<<25) | (1<<30) // Showing, visible
	if !n.disabled do states |= (1<<8) | (1<<24) // Enabled, sensitive
	if headless.readable_action(n) do states |= 1<<11
	if n.role == .Window && win.focused do states |= 1<<1
	if s.focus == i && i != 0 && win.focused do states |= 1<<12
	if n.role == .Check || n.role == .Radio do states |= 1<<41
	if n.role == .Tab do states |= 1<<22
	if n.toggle == .On do states |= n.role == .Tab ? 1<<23 : 1<<4
	if n.toggle == .Mixed do states |= 1<<32 // Indeterminate
	if editable(n) || n.role == .Password do states |= (1<<7) | (1<<26)
	put_u32(w, 8)
	put_u32(w, u32(states))
	put_u32(w, u32(states>>32))
}

put_level :: proc(w: ^Bus_Writer, v: f64) {
	put_align(w, 8)
	bytes := transmute([8]u8)v
	append(&w.bus.out, ..bytes[:])
}

// Keep whole percentages exact when widening the slider's fraction.
// Orca reads the decimal value as well as the percentage.
spi_level :: proc(level: f32) -> f64 {
	percent := int(level * 100 + 0.5)
	if f32(percent) / 100 == level do return f64(percent) / 100
	return f64(level)
}

spi_description :: proc(s: ^headless.Scene, n: headless.Accessible) -> string {
	if n.role == .Slider do return ""
	return headless.description(s, n)
}

put_cache_item :: proc(w: ^Bus_Writer, win: ^Window, i: int) {
	s := &win.reader.public
	n := s.items[i]
	put_ref(w, i, n.serial)
	put_ref(w, 0)
	put_parent(w, &win.appearance.access, i)
	put_u32(w, u32(i == 0 ? -1 : max(i-2, 0)))
	put_u32(w, u32(child_count(s, i)))
	put_interfaces(w, n)
	put_string(w, headless.phrase(s, n.title))
	put_u32(w, spi_role[n.role].id)
	put_string(w, spi_description(s, n))
	put_state(w, win, i)
}

respond :: proc(b: ^Bus, m: ^Bus_Message, signature := "") -> Bus_Writer {
	return bus_call(b, m.sender, "", "", "", signature, false, .Return, m.serial)
}

spi_error :: proc(b: ^Bus, m: ^Bus_Message, error: string) {
	w := bus_call(b, m.sender, "", "", "", "s", false, .Error, m.serial, error)
	put_string(&w, m.member)
	end_call(&w)
}

text_range :: proc(text: string, start, end: int) -> string {
	a, b, at := len(text), len(text), 0
	for _, i in text {
		if at == start do a = i
		if at == end {
			b = i
			break
		}
		at += 1
	}
	return text[min(a,b):b]
}

atspi_call :: proc(win: ^Window, m: ^Bus_Message) {
	a := &win.appearance.access
	b := &a.bus
	if m.iface == "org.freedesktop.DBus.Peer" && m.member == "Ping" {
		w := respond(b, m)
		end_call(&w)
		return
	}
	s := &win.reader.public
	i := 0
	if m.path != ROOT && m.path != CACHE_PATH {
		if !strings.has_prefix(m.path, BASE) {
			spi_error(b, m, "org.freedesktop.DBus.Error.UnknownObject")
			return
		}
		path, _, version := strings.partition(m.path[len(BASE):], "_")
		index, valid := strconv.parse_uint(path, 10)
		if valid && index > 1 && index < uint(len(s.items)) {
			serial, ok := strconv.parse_uint(version, 10)
			valid = ok && u64(serial) == s.items[index].serial
		}
		if !valid || index >= uint(len(s.items)) {
			spi_error(b, m, "org.freedesktop.DBus.Error.UnknownObject")
			return
		}
		i = int(index)
	}
	if len(s.items) < 2 {
		spi_error(b, m, "org.freedesktop.DBus.Error.UnknownObject")
		return
	}
	n := s.items[i]
	title := headless.phrase(s, n.title)
	value := headless.phrase(s, n.value)
	if n.role == .Text do value = title
	children := child_count(s, i)
	role := spi_role[n.role]
	r := &m.body
	w: Bus_Writer
	key := m.member
	switch m.iface {
	case CACHE:
		if key == "GetItems" {
			w = respond(b, m, "a"+ITEM_SIGNATURE)
			array := open_array(&w, 8)
			for _, j in s.items do put_cache_item(&w, win, j)
			close_array(&w, array)
		}
	case PROPERTIES:
		iface, prop := bus_string(r), bus_string(r)
		if key == "Get" {
			w = respond(b, m, "v")
			switch prop {
			case "Name": put_signature(&w, "s"); put_string(&w, title)
			case "Description":
				put_signature(&w, "s")
				put_string(&w, spi_description(s, n))
			case "Text":
				put_signature(&w, "s")
				put_string(&w, iface == VALUE && n.role == .Slider ? value : "")
			case "HelpText", "AccessibleId", "Version", "ToolkitVersion":
				put_signature(&w, "s")
				put_string(&w, "")
			case "ToolkitName": put_signature(&w, "s"); put_string(&w, "Skjár")
			case "AtspiVersion": put_signature(&w, "s"); put_string(&w, "2.1")
			case "Locale": put_signature(&w, "s"); put_string(&w, "en")
			case "version", "InterfaceVersion": put_signature(&w, "u"); put_u32(&w, 1)
			case "Parent": put_signature(&w, "(so)"); put_parent(&w, a, i)
			case "Id": put_signature(&w, "i"); put_u32(&w, a.id)
			case "ChildCount": put_signature(&w, "i"); put_u32(&w, u32(children))
			case "NActions": put_signature(&w, "i"); put_u32(&w, u32(headless.readable_action(n)))
			case "CharacterCount", "CaretOffset":
				part := value
				if prop == "CaretOffset" do part = value[:clamp(int(n.caret), 0, len(value))]
				put_signature(&w, "i")
				put_u32(&w, u32(utf8.rune_count_in_string(part)))
			case "MinimumValue", "MaximumValue", "MinimumIncrement", "CurrentValue":
				put_signature(&w, "d")
				put_level(&w, prop == "CurrentValue" ? spi_level(n.level) : prop == "MaximumValue" ? 1 : 0)
			case:
				resize(&b.out, w.start)
				spi_error(b, m, "org.freedesktop.DBus.Error.UnknownProperty")
				return
			}
		} else if key == "Set" {
			kind := bus_signature(r)
			if iface == APPLICATION && prop == "Id" && kind == "i" {
				a.id = bus_u32(r)
				w = respond(b, m)
			} else if iface == VALUE && prop == "CurrentValue" && kind == "d" {
				bus_align(r, 8)
				lo, hi := bus_u32(r), bus_u32(r)
				v := transmute(f64)(u64(lo) | u64(hi)<<32)
				if !r.bad && v >= 0 && v <= 1 && headless.request(win.reader, i, n.serial, .Set, f32(v)) {
					win.needs_redraw = true
					w = respond(b, m)
				}
			}
		}
	case ACCESSIBLE:
		switch key {
		case "GetChildren":
			w = respond(b, m, "a(so)")
			array := open_array(&w, 8)
			for j in 0 ..< children do put_ref(&w, i+1+j, s.items[i+1+j].serial)
			close_array(&w, array)
		case "GetChildAtIndex":
			j := int(bus_u32(r))
			w = respond(b, m, "(so)")
			if j < children do put_ref(&w, i+1+j, s.items[i+1+j].serial)
			else do put_ref(&w, -1)
		case "GetIndexInParent":
			w = respond(b, m, "i")
			put_u32(&w, u32(i == 0 ? -1 : max(0, i-2)))
		case "GetApplication": w = respond(b, m, "(so)"); put_ref(&w, 0)
		case "GetRole": w = respond(b, m, "u"); put_u32(&w, role.id)
		case "GetRoleName", "GetLocalizedRoleName": w = respond(b, m, "s"); put_string(&w, role.name)
		case "GetState": w = respond(b, m, "au"); put_state(&w, win, i)
		case "GetInterfaces": w = respond(b, m, "as"); put_interfaces(&w, n)
		case "GetAttributes", "GetRelationSet":
			w = respond(b, m, key == "GetAttributes" ? "a{ss}" : "a(ua(so))")
			close_array(&w, open_array(&w, 8))
		}
	case APPLICATION:
		if key == "GetLocale" || key == "GetApplicationBusAddress" {
			w = respond(b, m, "s")
			put_string(&w, key == "GetLocale" ? "en" : "")
		}
	case ACTION:
		switch key {
		case "GetName", "GetLocalizedName", "GetDescription", "GetKeyBinding":
			w = respond(b, m, "s")
			put_string(&w, key == "GetKeyBinding" ? "" : "press")
		case "GetActions":
			w = respond(b, m, "a(sss)")
			array := open_array(&w, 8)
			if headless.readable_action(n) {
				put_string(&w, "press")
				put_string(&w, "")
				put_string(&w, "")
			}
			close_array(&w, array)
		case "DoAction":
			ok := bus_u32(r) == 0 && !r.bad && headless.request(win.reader, i, n.serial, .Press)
			win.needs_redraw |= ok
			w = respond(b, m, "b")
			put_u32(&w, u32(ok))
		}
	case COMPONENT:
		w = component_call(win, m, i)
	case TEXT:
		switch key {
		case "GetText":
			start, end := int(i32(bus_u32(r))), int(i32(bus_u32(r)))
			w = respond(b, m, "s")
			put_string(&w, text_range(value, start, end))
		case "GetStringAtOffset", "GetTextAtOffset":
			at, granularity := int(bus_u32(r)), bus_u32(r)
			first, last := 0, utf8.rune_count_in_string(value)
			if granularity == 0 {
				first, last = min(at, last), min(at+1, last)
			} else if granularity == 1 {
				j := 0
				for c in value {
					if c == ' ' || c == '\t' || c == '\n' {
						if j < at do first = j+1
						else {
							last = j+int(at == j)
							break
						}
					}
					j += 1
				}
			}
			w = respond(b, m, "sii")
			put_string(&w, text_range(value, first, last))
			put_u32(&w, u32(first))
			put_u32(&w, u32(last))
		case "GetCharacterAtOffset":
			at := int(bus_u32(r))
			c, _ := utf8.decode_rune_in_string(text_range(value, at, at+1))
			w = respond(b, m, "i")
			put_u32(&w, u32(c))
		case "GetNSelections":
			w = respond(b, m, "i")
			put_u32(&w, u32(n.caret != n.mark))
		case "GetSelection":
			w = respond(b, m, "ii")
			if bus_u32(r) == 0 && n.caret != n.mark {
				left := clamp(int(min(n.caret, n.mark)), 0, len(value))
				right := clamp(int(max(n.caret, n.mark)), left, len(value))
				start := utf8.rune_count_in_string(value[:left])
				put_u32(&w, u32(start))
				put_u32(&w, u32(start+utf8.rune_count_in_string(value[left:right])))
			} else {
				put_u32(&w, 0)
				put_u32(&w, 0)
			}
		}
	}
	if w.bus != nil do end_call(&w)
	else do spi_error(b, m, "org.freedesktop.DBus.Error.UnknownMethod")
}

component_call :: proc(win: ^Window, m: ^Bus_Message, i: int) -> (w: Bus_Writer) {
	a := &win.appearance.access
	b := &a.bus
	s := &win.reader.public
	r := &m.body
	key := m.member
	x, y := i32(0), i32(0)
	if key == "Contains" || key == "GetAccessibleAtPoint" {
		x, y = i32(bus_u32(r)), i32(bus_u32(r))
	}
	shift: [2]i32
	if m.contents != "" && bus_u32(r) == 0 do shift = a.position
	bounds := s.items[i].bounds
	scale := s.scale
	if win.native.x11.open do scale *= pixel_scale(win)
	switch key {
	case "GetPosition", "GetExtents", "GetSize":
		w = respond(b, m, key == "GetExtents" ? "(iiii)" : "ii")
		if key != "GetSize" {
			put_u32(&w, u32(i32(bounds.x*scale)+shift.x))
			put_u32(&w, u32(i32(bounds.y*scale)+shift.y))
		}
		if key != "GetPosition" {
			put_u32(&w, u32(bounds.w*scale))
			put_u32(&w, u32(bounds.h*scale))
		}
	case "GetLayer": w = respond(b, m, "u"); put_u32(&w, 3)
	case "GetMDIZOrder": w = respond(b, m, "n"); append(&b.out, 0, 0)
	case "GetAlpha": w = respond(b, m, "d"); put_level(&w, 1)
	case "GrabFocus":
		ok := headless.request(win.reader, i, s.items[i].serial, .Focus)
		win.needs_redraw |= ok
		w = respond(b, m, "b")
		put_u32(&w, u32(ok))
	case "Contains", "GetAccessibleAtPoint":
		px, py := f32(x-shift.x)/scale, f32(y-shift.y)/scale
		if key == "Contains" {
			w = respond(b, m, "b")
			put_u32(&w, u32(headless.contains(bounds, px, py)))
		} else {
			w = respond(b, m, "(so)")
			target := -1
			#reverse for n, j in s.items {
				if headless.contains(n.bounds, px, py) {
					target = j
					break
				}
			}
			put_ref(&w, target, target >= 0 ? s.items[target].serial : 0)
		}
	}
	return
}
