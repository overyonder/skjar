#+private
package platform

import "../headless"
import "base:runtime"
import "core:sync"
import w "core:sys/windows"

// IRawElementProviderFragment. The OS supplies the runtime ID
// and the native parent for the root. Children are in reading order.
ui_navigate :: proc "system" (p: ^Interface, direction: i32, out: ^rawptr) -> u32 {
	context = runtime.default_context()
	a, i := p.node.tree, p.node.index
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	items := a.reader.public.items[:]
	out^ = nil
	if !current(p.node) do return 0x80040201
	next := 0
	if p.node.api == .Choice {
		switch direction {
		case 0:
			first := first_choice(items, i)
			return give(part(a, first, .Fragment, true), out)
		case 1: if peers(items, i, i+1) do next = i+1
		case 2: if peers(items, i-1, i) do next = i-1
		}
		return give(part(a, next, .Fragment), out)
	}
	group := p.node.api == .Selection
	switch direction {
	case 0: if i > 1 do next = 1
	case 1:
		if group do next = after_choices(items, i)
		else if i > 1 do next = i+1
	case 2: if i > 2 do next = i-1
	case 3:
		if group do return give(part(a, i, .Fragment), out)
		if i == 1 do next = 2
	case 4:
		if group {
			last := after_choices(items, i)-1
			return give(part(a, last, .Fragment), out)
		}
		if i == 1 && len(items) > 2 do next = len(items)-1
	}
	if next >= 2 && next < len(items) && is_choice(items[next]) {
		first := first_choice(items, next)
		return give(part(a, first, .Fragment, true), out)
	}
	return give(part(a, next, .Fragment), out)
}

ui_id :: proc "system" (p: ^Interface, out: ^rawptr) -> u32 {
	out^ = nil
	if p.node.index == 1 do return w.S_OK
	count := 3 + int(p.node.api == .Selection)
	out^ = SafeArrayCreateVector(3, 0, u32(count))
	if out^ == nil do return w.E_OUTOFMEMORY
	id := [4]i32{3, i32(p.node.serial), i32(p.node.serial>>32), 1}
	for &v, j in id[:count] {
		i := i32(j)
		if rc := SafeArrayPutElement(out^, &i, &v); rc != 0 {
			SafeArrayDestroy(out^)
			out^ = nil
			return rc
		}
	}
	return w.S_OK
}

ui_bounds :: proc "system" (p: ^Interface, out: ^[4]f64) -> u32 {
	context = runtime.default_context()
	a, i := p.node.tree, p.node.index
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	s := &a.reader.public
	if !current(p.node) do return 0x80040201
	pos: w.POINT
	w.ClientToScreen(a.hwnd, &pos)
	scale := s.scale * f32(w.GetDpiForWindow(a.hwnd))/96
	r := s.items[i].bounds
	if p.node.api == .Selection {
		for item in s.items[i+1:after_choices(s.items[:], i)] {
			b := item.bounds
			left, top := min(r.x,b.x), min(r.y,b.y)
			r = {
				left, top, max(r.x+r.w,b.x+b.w)-left,
				max(r.y+r.h,b.y+b.h)-top,
			}
		}
	}
	out^ = {f64(pos.x)+f64(r.x*scale), f64(pos.y)+f64(r.y*scale), f64(r.w*scale), f64(r.h*scale)}
	return w.S_OK
}

ui_empty :: proc "system" (_: ^Interface, out: ^rawptr) -> u32 {
	out^ = nil
	return w.S_OK
}

ui_root :: proc "system" (p: ^Interface, out: ^rawptr) -> u32 {
	context = runtime.default_context()
	a := p.node.tree
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	return give(part(a, 1, .Root), out)
}

ui_point :: proc "system" (p: ^Interface, x, y: f64, out: ^rawptr) -> u32 {
	context = runtime.default_context()
	a := p.node.tree
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	out^ = nil
	if !current(p.node) do return 0x80040201
	s := &a.reader.public
	pos: w.POINT
	w.ClientToScreen(a.hwnd, &pos)
	scale := s.scale * f32(w.GetDpiForWindow(a.hwnd))/96
	u, v := (f32(x)-f32(pos.x))/scale, (f32(y)-f32(pos.y))/scale
	#reverse for n, i in s.items {
		if headless.contains(n.bounds, u, v) do return give(part(a, i, .Fragment), out)
	}
	return w.S_OK
}

ui_focused :: proc "system" (p: ^Interface, out: ^rawptr) -> u32 {
	context = runtime.default_context()
	a := p.node.tree
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	return give(part(a, a.reader.public.focus, .Fragment), out)
}

ui_request :: proc(p: ^Interface, act: headless.Read_Action, value := f32(0)) -> u32 {
	a := p.node.tree
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	if !current(p.node) do return 0x80040201
	if !headless.request(a.reader, p.node.index, p.node.serial, act, value) do return 0x80040200
	w.PostMessageW(a.hwnd, w.WM_APP, 1, 0)
	return w.S_OK
}

ui_focus :: proc "system" (p: ^Interface) -> u32 {
	context = runtime.default_context()
	if p.node.api == .Selection do return 0x80131509
	return ui_request(p, .Focus)
}

ui_activate :: proc "system" (p: ^Interface) -> u32 {
	context = runtime.default_context()
	return ui_request(p, .Press)
}

ui_toggle_state :: proc "system" (p: ^Interface, out: ^i32) -> u32 {
	v: Variant
	rc := ui_property(p, 30086, &v)
	out^ = i32(v.data[0])
	return rc
}

ui_change_value :: proc "system" (p: ^Interface, value: f64) -> u32 {
	context = runtime.default_context()
	if !(value >= 0 && value <= 100) do return w.E_INVALIDARG
	return ui_request(p, .Set, f32(value)/100)
}

ui_level :: proc "system" (p: ^Interface, out: ^f64) -> u32 {
	context = runtime.default_context()
	a, i := p.node.tree, p.node.index
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	if !current(p.node) do return 0x80040201
	level := max(0, a.reader.public.items[i].level)
	out^ = headless.accessible_level(level, 100)
	return w.S_OK
}

ui_read_only :: proc "system" (p: ^Interface, out: ^i32) -> u32 {
	context = runtime.default_context()
	a, i := p.node.tree, p.node.index
	sync.mutex_lock(&a.reader.guard)
	defer sync.mutex_unlock(&a.reader.guard)
	if !current(p.node) do return 0x80040201
	n := a.reader.public.items[i]
	out^ = i32(n.disabled || n.role != .Slider && headless.editor(&a.reader.public, i) == nil)
	return w.S_OK
}

ui_max :: proc "system" (_: ^Interface, out: ^f64) -> u32 {out^ = 100; return w.S_OK}
ui_min :: proc "system" (_: ^Interface, out: ^f64) -> u32 {out^ = 0; return w.S_OK}
ui_large :: proc "system" (_: ^Interface, out: ^f64) -> u32 {out^ = 10; return w.S_OK}
ui_small :: proc "system" (_: ^Interface, out: ^f64) -> u32 {out^ = 1; return w.S_OK}

ui_text_value :: proc "system" (p: ^Interface, out: ^rawptr) -> u32 {
	v: Variant
	rc := ui_property(p, 30045, &v)
	out^ = rawptr(v.data[0])
	return rc
}

ui_text_set :: proc "system" (p: ^Interface, text: w.LPCWSTR) -> u32 {
	context = runtime.default_context()
	if text == nil do return w.E_INVALIDARG
	a, i := p.node.tree, p.node.index
	r := a.reader
	sync.mutex_lock(&r.guard)
	defer sync.mutex_unlock(&r.guard)
	if !current(p.node) do return 0x80040201
	n := r.public.items[i]
	if n.disabled do return 0x80040200
	e := headless.editor(&r.public, i)
	if role_api(n.role) != .Value || e == nil do return 0x80040204
	if r.pending.action == .Replace do return 0x80131509

	// Convert directly into the queue. The Windows count
	// includes a terminator, the editor's UTF-8 limit does not.
	size := w.WideCharToMultiByte(
		w.CP_UTF8, w.WC_ERR_INVALID_CHARS, text, -1, nil, 0, nil, nil,
	)
	if size <= 0 || int(size)-1 > e.limit do return w.E_INVALIDARG
	buf := &r.pending.edit.text
	if resize(buf, size) != nil do return w.E_OUTOFMEMORY
	written := w.WideCharToMultiByte(
		w.CP_UTF8, w.WC_ERR_INVALID_CHARS, text, -1, raw_data(buf^[:]), size, nil, nil,
	)
	if written != size do return w.E_INVALIDARG
	resize(buf, size-1)
	if !headless.request(r, i, p.node.serial, .Replace) do return w.E_INVALIDARG
	w.PostMessageW(a.hwnd, w.WM_APP, 1, 0)
	return w.S_OK
}

simple_vt := [?]rawptr{rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release), rawptr(ui_options), rawptr(ui_pattern), rawptr(ui_property), rawptr(ui_host)}
fragment_vt := [?]rawptr{rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release), rawptr(ui_navigate), rawptr(ui_id), rawptr(ui_bounds), rawptr(ui_empty), rawptr(ui_focus), rawptr(ui_root)}
root_vt := [?]rawptr{rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release), rawptr(ui_point), rawptr(ui_focused)}
invoke_vt := [?]rawptr{rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release), rawptr(ui_activate)}
toggle_vt := [?]rawptr{rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release), rawptr(ui_activate), rawptr(ui_toggle_state)}
range_vt := [?]rawptr{rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release), rawptr(ui_change_value), rawptr(ui_level), rawptr(ui_read_only), rawptr(ui_max), rawptr(ui_min), rawptr(ui_large), rawptr(ui_small)}
value_vt := [?]rawptr{rawptr(ui_query), rawptr(ui_add_ref), rawptr(ui_release), rawptr(ui_text_set), rawptr(ui_text_value), rawptr(ui_read_only)}

tables := [Automation_API]rawptr{
	.Simple = &simple_vt, .Fragment = &fragment_vt, .Root = &root_vt,
	.Invoke = &invoke_vt, .Toggle = &toggle_vt, .Range = &range_vt, .Value = &value_vt,
	.Choice = &choice_vt, .Selection = &selection_vt,
}
