#+private
package platform

import "../headless"
import "base:runtime"
import "core:sync"
import w "core:sys/windows"

// A run of adjacent tabs or radio buttons is one UIA selection
// container. Build its provider only when a client asks for it.
// The group and its first option have distinct runtime IDs.
is_choice :: #force_inline proc(n: headless.Accessible) -> bool {
	return n.role == .Tab || n.role == .Radio
}

peers :: #force_inline proc(
	items: []headless.Accessible, i, j: int,
) -> bool {
	return i >= 2 && j < len(items) &&
	       items[i].role == items[j].role &&
	       items[i].layer == items[j].layer
}

first_choice :: proc(items: []headless.Accessible, i: int) -> int {
	first := i
	for peers(items, first-1, first) do first -= 1
	return first
}

after_choices :: proc(items: []headless.Accessible, i: int) -> int {
	last := i+1
	for peers(items, i, last) do last += 1
	return last
}

// Selection never toggles a selected option back off. Removing
// the only choice or adding a second one is not a valid operation.
ui_select_choice :: proc "system" (p: ^Interface) -> u32 {
	context = runtime.default_context()
	a, i := p.node.tree, p.node.index
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	if !current(p.node) do return 0x80040201
	item := a.reader.public.items[i]
	if item.disabled do return 0x80040200
	if item.toggle == .On do return w.S_OK
	if !headless.request(a.reader, i, item.serial, .Press) do return 0x80040200
	w.PostMessageW(a.hwnd, w.WM_APP, 1, 0)
	return w.S_OK
}

ui_choice_on :: proc "system" (p: ^Interface, out: ^i32) -> u32 {
	v: Variant
	rc := ui_property(p, 30079, &v)
	out^ = i32(v.data[0] != 0)
	return rc
}

ui_choice_add :: proc "system" (p: ^Interface) -> u32 {
	on: i32
	if rc := ui_choice_on(p, &on); rc != 0 do return rc
	return on != 0 ? w.S_OK : 0x80131509
}

ui_choice_remove :: proc "system" (p: ^Interface) -> u32 {
	on: i32
	if rc := ui_choice_on(p, &on); rc != 0 do return rc
	return on == 0 ? w.S_OK : 0x80131509
}

ui_container :: proc "system" (p: ^Interface, out: ^rawptr) -> u32 {
	v: Variant
	rc := ui_property(p, 30080, &v)
	out^ = rawptr(v.data[0])
	return rc
}

ui_selection :: proc "system" (p: ^Interface, out: ^rawptr) -> u32 {
	context = runtime.default_context()
	a, first := p.node.tree, p.node.index
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	out^ = nil
	if !current(p.node) do return 0x80040201
	items := a.reader.public.items[:]
	selected := 0
	for i in first..<after_choices(items, first) {
		if items[i].toggle == .On {
			selected = i
			break
		}
	}
	// VT_UNKNOWN. SafeArrayPutElement takes its own reference.
	out^ = SafeArrayCreateVector(13, 0, u32(selected != 0))
	if out^ == nil do return w.E_OUTOFMEMORY
	if selected != 0 {
		index: i32
		child := part(a, selected, .Simple)
		if rc := SafeArrayPutElement(out^, &index, child); rc != 0 {
			SafeArrayDestroy(out^)
			out^ = nil
			return rc
		}
	}
	return w.S_OK
}

ui_multiple :: proc "system" (_: ^Interface, out: ^i32) -> u32 {
	out^ = 0
	return w.S_OK
}

ui_required :: proc "system" (_: ^Interface, out: ^i32) -> u32 {
	out^ = 1
	return w.S_OK
}

choice_vt := [?]rawptr{
	rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release),
	rawptr(ui_select_choice), rawptr(ui_choice_add),
	rawptr(ui_choice_remove), rawptr(ui_choice_on),
	rawptr(ui_container),
}

selection_vt := [?]rawptr{
	rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release),
	rawptr(ui_selection), rawptr(ui_multiple), rawptr(ui_required),
}
