package platform

import "../headless"
import "base:runtime"
import "core:sync"
import w "core:sys/windows"
import "core:unicode/utf16"

// UI Automation owns no pointers into a frame. Each control holds
// the window data until the last client releases its COM interface.
@(private)
Automation :: struct {
	reader: ^headless.Reader,
	hwnd:   w.HWND,
	nodes:  [dynamic]^Provider,
	refs:   u32,
	dll:    w.HMODULE,
	send:   proc "system" (h: w.HWND, wp: w.WPARAM, lp: w.LPARAM, p: ^Interface) -> w.LRESULT,
	host:   proc "system" (h: w.HWND, p: ^rawptr) -> u32,
	event:  proc "system" (p: ^Interface, code: i32) -> u32,
	change: proc "system" (p: ^Interface, kind: i32, id: [^]i32, n: i32) -> u32,
	notify: proc "system" (p: ^Interface, key: i32, before, after: Variant) -> u32,
	announce: proc "system" (p: ^Interface, kind, processing: i32, text, activity: [^]u16) -> u32,
}

@(private)
automation_root :: proc(win: ^Window, wp: w.WPARAM, lp: w.LPARAM) -> w.LRESULT {
	a := win.native.access
	if a == nil {
		if win.caption == nil do return 0
		dll := w.LoadLibraryExW(w.L("UIAutomationCore.dll"), nil, {.LOAD_LIBRARY_SEARCH_SYSTEM32})
		if dll == nil do return 0
		context.allocator = runtime.heap_allocator()
		a = new(Automation)
		a.dll, a.hwnd, a.refs = dll, win.native.hwnd, 1
		a.send = auto_cast w.GetProcAddress(dll, "UiaReturnRawElementProvider")
		a.host = auto_cast w.GetProcAddress(dll, "UiaHostProviderFromHwnd")
		a.event = auto_cast w.GetProcAddress(dll, "UiaRaiseAutomationEvent")
		a.change = auto_cast w.GetProcAddress(dll, "UiaRaiseStructureChangedEvent")
		a.notify = auto_cast w.GetProcAddress(dll, "UiaRaiseAutomationPropertyChangedEvent")
		a.announce = auto_cast w.GetProcAddress(dll, "UiaRaiseNotificationEvent")
		if a.send == nil || a.host == nil || a.event == nil || a.change == nil || a.notify == nil {
			free(a)
			w.FreeLibrary(dll)
			return 0
		}
		win.reader = headless.new_reader()
		headless.reader_frame(win.reader, string(win.caption), 0, 0, 1)
		headless.publish_reader(win.reader)
		a.reader = win.reader
		a.nodes.allocator = context.allocator
		win.native.access, win.needs_redraw = a, true
	}
	return a.send(a.hwnd, wp, lp, provider(a, 1))
}

@(private)
close_automation :: proc(win: ^Window) {
	a := win.native.access
	if a == nil do return
	sync.mutex_lock(&a.reader.guard)
	a.hwnd = nil
	sync.mutex_unlock(&a.reader.guard)
	win.reader, win.native.access = nil, nil
	a.send(win.native.hwnd, 0, 0, nil)
	for n in a.nodes do if n != nil do ui_release(&n.parts[0])
	delete(a.nodes)
	drop_automation(a)
}

@(private)
drop_automation :: proc(a: ^Automation) -> u32 {
	before := sync.atomic_sub(&a.refs, 1)
	if before == 1 {
		headless.destroy_reader(a.reader)
		w.FreeLibrary(a.dll)
		free(a, runtime.heap_allocator())
	}
	return before-1
}

publish_access :: proc(win: ^Window) {
	a := win.native.access
	if a == nil do return
	// The editor now has focus. Wake hosts which only draw
	// on input to dispatch its pending text.
	if a.reader.request.edit.reader != nil do w.PostMessageW(a.hwnd, w.WM_APP, 1, 0)
	s, old := &a.reader.public, &a.reader.build
	changed := len(s.items) != len(old.items)
	sync.mutex_lock(&a.reader.guard)
	for &node in a.nodes {
		if node != nil && !current(node) {
			ui_release(&node.parts[0])
			node = nil
		}
	}
	sync.mutex_unlock(&a.reader.guard)
	for n, i in s.items {
		if i >= len(old.items) do break
		prev := old.items[i]
		if n.serial != prev.serial {
			changed = true
			continue
		}
		if n.toggle != prev.toggle {
			if is_choice(n) {
				// SelectionItem_ElementSelected / RemovedFromSelection
				a.event(provider(a, i), n.toggle == .On ? 20012 : 20011)
			}
			key: i32 = n.role == .Check ? 30086 : 30079
			before := Variant{kind = 3, data = {uintptr(prev.toggle), 0}}
			after := Variant{kind = 3, data = {uintptr(n.toggle), 0}}
			if key == 30079 {
				before.kind, after.kind = 11, 11
				before.data[0] *= 0xffff
				after.data[0] *= 0xffff
			}
			a.notify(provider(a, i), key, before, after)
		}
		if n.level != prev.level &&
		   (n.role != .Slider || i == s.adjusted && i == s.focus) {
			x := headless.accessible_level(prev.level, 100)
			y := headless.accessible_level(n.level, 100)
			before := Variant{kind = 5, data = {transmute(uintptr)x, 0}}
			after := Variant{kind = 5, data = {transmute(uintptr)y, 0}}
			a.notify(provider(a, i), 30047, before, after)
		}
		if role_api(n.role) == .Value && s.focus == i {
			value, prior := headless.phrase(s, n.value), headless.phrase(old, prev.value)
			if value != prior {
				left, right := new_bstr(prior), new_bstr(value)
				before := Variant{kind = 8, data = {uintptr(left), 0}}
				after := Variant{kind = 8, data = {uintptr(right), 0}}
				a.notify(provider(a, i), 30045, before, after)
				SysFreeString(left)
				SysFreeString(right)
			}
		}
	}
	if changed do a.change(provider(a, 1), 2, nil, 0) // ChildrenInvalidated
	i := s.focus
	if i == 0 do return
	if headless.focus_changed(s, old) {
		a.event(provider(a, i), 20005)
		return
	}
	// Narrator rounds changes to whole percentages. Speak the clock
	// on manual steps only, never on the recording's own ticks.
	if s.adjusted != i || a.announce == nil do return
	n := s.items[i]
	if n.role != .Slider || n.value == {} || n.level == old.items[i].level do return
	text := new_bstr(headless.phrase(s, n.value))
	activity := new_bstr("SliderValue")
	if text != nil && activity != nil {
		Other :: 4
		Important_Most_Recent :: 1
		a.announce(provider(a, i), Other, Important_Most_Recent, text, activity)
	}
	SysFreeString(text)
	SysFreeString(activity)
}

@(private)
Automation_API :: enum {
	Simple, Fragment, Root, Invoke, Toggle, Range, Value,
	Choice, Selection,
}

@(private)
Provider :: struct {
	// Simple, Fragment and at most one role-specific interface.
	parts: [3]Interface,
	api: Automation_API,
	tree:  ^Automation,
	index: int,
	serial: u64,
	refs: u32,
}

@(private)
current :: proc(node: ^Provider) -> bool {
	a := node.tree
	items, i := a.reader.public.items[:], node.index
	if a.hwnd == nil || i >= len(items) || node.serial != items[i].serial {
		return false
	}
	return node.api != .Selection || !peers(items, i-1, i)
}

@(private)
Interface :: struct {
	table: rawptr,
	node:  ^Provider,
}

@(private)
Variant :: struct {
	kind: u16,
	reserved: [3]u16,
	data: [2]uintptr,
}

foreign import aut32 "system:OleAut32.lib"
@(default_calling_convention = "system")
foreign aut32 {
	SysAllocStringLen :: proc(s: [^]u16, n: u32) -> [^]u16 ---
	SysFreeString :: proc(s: [^]u16) ---
	SafeArrayCreateVector :: proc(vt: u16, lo: i32, n: u32) -> rawptr ---
	SafeArrayPutElement :: proc(a: rawptr, i: ^i32, v: rawptr) -> u32 ---
	SafeArrayDestroy :: proc(a: rawptr) -> u32 ---
}

@(private)
new_bstr :: proc(parts: ..string) -> [^]u16 {
	n := 0
	for text in parts {
		for ch in text do n += ch > 0xffff ? 2 : 1
	}
	buf := SysAllocStringLen(nil, u32(n))
	if buf == nil do return nil
	at := 0
	for text in parts do at += utf16.encode_string(buf[at:n], text)
	return buf
}

@(private)
provider :: proc(a: ^Automation, i: int) -> ^Interface {
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	return part(a, i, .Simple)
}

@(private)
part :: proc(
	a: ^Automation, i: int, kind: Automation_API, group := false,
) -> ^Interface {
	items := a.reader.public.items[:]
	if i < 1 || i >= len(items) || a.hwnd == nil do return nil
	slot := i*2 + int(group)
	if slot >= len(a.nodes) do resize(&a.nodes, slot+1)
	if prev := a.nodes[slot]; prev != nil && !current(prev) {
		ui_release(&prev.parts[0])
		a.nodes[slot] = nil
	}
	if a.nodes[slot] == nil {
		n := new(Provider, runtime.heap_allocator())
		n.tree, n.index = a, i
		n.serial, n.refs = items[i].serial, 1
		n.api = group ? .Selection : role_api(items[i].role)
		sync.atomic_add(&a.refs, 1)
		n.parts = {
			{tables[.Simple], n}, {tables[.Fragment], n},
			{tables[n.api], n},
		}
		a.nodes[slot] = n
	}
	n := a.nodes[slot]
	if kind == .Simple do return &n.parts[0]
	if kind == .Fragment do return &n.parts[1]
	if kind == n.api do return &n.parts[2]
	return nil
}

@(private)
give :: proc(item: ^Interface, out: ^rawptr) -> u32 {
	if item != nil do ui_add_ref(item)
	out^ = item
	return w.S_OK
}

@(private)
ui_add_ref :: proc "system" (p: ^Interface) -> u32 {
	return sync.atomic_add(&p.node.refs, 1)+1
}

@(private)
ui_release :: proc "system" (p: ^Interface) -> u32 {
	context = runtime.default_context()
	before := sync.atomic_sub(&p.node.refs, 1)
	if before == 1 {
		a := p.node.tree
		free(p.node, runtime.heap_allocator())
		drop_automation(a)
	}
	return before-1
}

@(private)
iid_unknown := w.GUID{0,0,0,{0xc0,0,0,0,0,0,0,0x46}}

@(private)
interfaces := [Automation_API]w.GUID{
	.Simple   = {0xd6dd68d1,0x86fd,0x4332,{0x86,0x66,0x9a,0xbe,0xde,0xa2,0xd2,0x4c}},
	.Fragment = {0xf7063da8,0x8359,0x439c,{0x92,0x97,0xbb,0xc5,0x29,0x9a,0x7d,0x87}},
	.Root     = {0x620ce2a5,0xab8f,0x40a9,{0x86,0xcb,0xde,0x3c,0x75,0x59,0x9b,0x58}},
	.Invoke   = {0x54fcb24b,0xe18e,0x47a2,{0xb4,0xd3,0xec,0xcb,0xe7,0x75,0x99,0xa2}},
	.Toggle   = {0x56d00bd0,0xc4f4,0x433c,{0xa8,0x36,0x1a,0x52,0xa5,0x7e,0x08,0x92}},
	.Range    = {0x36dc7aef,0x33e6,0x4691,{0xaf,0xe1,0x2b,0xe7,0x27,0x4b,0x3d,0x33}},
	.Value    = {0xc7935180,0x6fb3,0x4201,{0xb1,0x74,0x7d,0xf7,0x3a,0xdb,0xf6,0x4a}},
	.Choice = {0x2acad808,0xb2d4,0x452d,{0xa4,0x07,0x91,0xff,0x1a,0xd1,0x67,0xb2}},
	.Selection = {0xfb8b03af,0x3bdf,0x48d4,{0xbd,0x36,0x1a,0x65,0x79,0x3b,0xe1,0x68}},
}

@(private)
role_api :: proc(role: headless.Role) -> Automation_API {
	#partial switch role {
	case .Window:            return .Root
	case .Check:             return .Toggle
	case .Button, .Link:     return .Invoke
	case .Tab, .Radio:       return .Choice
	case .Slider, .Progress: return .Range
	case .Field, .Search:    return .Value
	}
	return .Simple
}

@(private)
ui_query :: proc "system" (p: ^Interface, id: ^w.GUID, out: ^rawptr) -> u32 {
	context = runtime.default_context()
	node := p.node
	if id^ == iid_unknown || id^ == interfaces[.Simple] do return give(&node.parts[0], out)
	if id^ == interfaces[.Fragment] do return give(&node.parts[1], out)
	out^ = nil
	a := node.tree
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	if !current(node) do return 0x80040201
	if id^ == interfaces[node.api] do return give(&node.parts[2], out)
	return w.E_NOINTERFACE
}

@(private)
ui_options :: proc "system" (_: ^Interface, flags: ^u32) -> u32 {
	flags^ = 2 // ServerSideProvider
	return w.S_OK
}

@(private)
ui_pattern :: proc "system" (p: ^Interface, id: i32, out: ^rawptr) -> u32 {
	out^ = nil
	kind: Automation_API
	switch id {
	case 10000: kind = .Invoke
	case 10001: kind = .Selection
	case 10002: kind = .Value
	case 10003: kind = .Range
	case 10010: kind = .Choice
	case 10015: kind = .Toggle
	case: return w.S_OK
	}
	status := ui_query(p, &interfaces[kind], out)
	return status == w.E_NOINTERFACE ? w.S_OK : status
}

@(private)
ui_roles := [headless.Role]uintptr{
	.Application = 50032, .Window = 50032, .Text = 50020, .Button = 50000,
	.Check = 50002, .Radio = 50013, .Tab = 50019, .Link = 50005,
	.Search = 50004, .Field = 50004, .Password = 50004, .Slider = 50015,
	.Progress = 50012, .Image = 50006,
}

@(private)
ui_property :: proc "system" (p: ^Interface, id: i32, out: ^Variant) -> u32 {
	context = runtime.default_context()
	a, i := p.node.tree, p.node.index
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	out^ = {}
	s := &a.reader.public
	if !current(p.node) do return 0x80040201
	n := s.items[i]
	yes := false
	if p.node.api == .Selection {
		switch id {
		case 30003:
			// Tab or radio group
			out.kind, out.data[0] = 3, n.role == .Tab ? 50018 : 50026
		case 30010, 30016, 30037, 30061: yes = true
		case 30008, 30009, 30017, 30060: yes = false
		case: return w.S_OK
		}
	} else do switch id {
	case 30003: out.kind, out.data[0] = 3, ui_roles[n.role]
	case 30005:
		// On window entry Narrator can drop a second announcement.
		// Include the visible clock in the label it requests on focus.
		title := headless.phrase(s, n.title)
		out.kind = 8
		if n.role == .Slider && n.value != {} {
			out.data[0] = uintptr(new_bstr(title, ", ", headless.phrase(s, n.value)))
		} else {
			out.data[0] = uintptr(new_bstr(title))
		}
	case 30008: yes = s.focus == i
	case 30009: yes = headless.readable_action(n)
	case 30010: yes = !n.disabled
	case 30013: out.kind, out.data[0] = 8, uintptr(new_bstr(headless.description(s, n)))
	case 30016, 30017: yes = true
	case 30019: yes = n.role == .Password
	case 30036: yes = p.node.api == .Choice
	case 30045:
		if role_api(n.role) != .Value do return w.S_OK
		out.kind, out.data[0] = 8, uintptr(new_bstr(headless.phrase(s, n.value)))
	case 30046:
		if role_api(n.role) != .Value do return w.S_OK
		yes = n.disabled || headless.editor(s, i) == nil
	case 30079: yes = n.toggle == .On
	case 30080:
		if p.node.api != .Choice do return w.S_OK
		first := first_choice(s.items[:], i)
		container := part(a, first, .Simple, true)
		ui_add_ref(container)
		out.kind, out.data[0] = 13, uintptr(container)
	case 30086:
		if n.role != .Check do return w.S_OK
		out.kind, out.data[0] = 3, uintptr(n.toggle)
	case: return w.S_OK
	}
	if out.kind == 0 do out.kind, out.data[0] = 11, yes ? 0xffff : 0
	return w.S_OK
}

@(private)
ui_host :: proc "system" (p: ^Interface, out: ^rawptr) -> u32 {
	context = runtime.default_context()
	out^ = nil
	if p.node.index != 1 do return w.S_OK
	a := p.node.tree
	sync.mutex_lock(&a.reader.guard)
	hwnd := a.hwnd
	sync.mutex_unlock(&a.reader.guard)
	if hwnd == nil do return 0x80040201
	return a.host(hwnd, out)
}
