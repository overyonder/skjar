package headless

import "base:runtime"
import "core:sync"

// The window turns this on only when the desktop requests
// accessibility. A native callback can read the last complete
// frame while the draw thread is still preparing the next.
Role :: enum u8 {
	Application, Window, Text, Button, Check, Radio, Tab,
	Link, Search, Field, Password, Slider, Progress, Image,
}

Toggle :: enum u8 {Off, On, Mixed}

Accessible :: struct {
	bounds: Rect,
	id, serial: u64,
	title:  Phrase,
	value:  Phrase,
	level:  f32,
	caret, mark: i32,
	role:   Role,
	layer:  u8,
	disabled: bool,
	toggle: Toggle,
}

Phrase :: struct {start, end: i32}

Scene :: struct {
	items: [dynamic]Accessible,
	words: [dynamic]u8,
	editors: [dynamic]Reader_Editor,
	focus, adjusted: int,
	scale: f32,
	// The application identifies the active page, dialog and
	// selection. Full input shields change the visible layer.
	scope: [4]int,
	layer: u8,
}

Read_Action :: enum u8 {None, Focus, Press, Set, Replace}

// Only editors need this information. Keep it off every
// other item in a long table. Addresses identify controls
// across the focus handoff and are never dereferenced.
Reader_Editor :: struct {
	index:  int,
	owner:  uintptr,
	buffer: uintptr,
	limit:  int,
	kind:   Entry,
	hex:    bool,
}

Replacement :: struct {
	reader: ^Reader,
	target: Reader_Editor,
	text:   [dynamic]u8,
}

Request :: struct {
	serial: u64,
	index:  int,
	action: Read_Action,
	value:  f32,
	edit:   Replacement,
}

@(private)
Description :: struct {
	title, value: Phrase,
	caret, mark: int,
	key: u64,
	role: Role,
	toggle: Toggle,
	focused: bool,
}

Reader :: struct {
	guard:   sync.Mutex,
	public:  Scene,
	pending: Request,
	// Only the draw thread writes these fields.
	build:   Scene,
	request: Request,
	edit:    Replacement,
	next:    Description,
	last:    int,
	serial:  u64,
}

new_reader :: proc() -> ^Reader {
	allocator := runtime.heap_allocator()
	r := new(Reader, allocator)
	for scene in ([2]^Scene{&r.build, &r.public}) {
		scene.items.allocator = allocator
		scene.words.allocator = allocator
		scene.editors.allocator = allocator
	}
	r.pending.edit.text.allocator = allocator
	r.request.edit.text.allocator = allocator
	r.edit.text.allocator = allocator
	return r
}

destroy_reader :: proc(r: ^Reader) {
	if r == nil do return
	delete(r.public.items)
	delete(r.public.words)
	delete(r.public.editors)
	delete(r.build.items)
	delete(r.build.words)
	delete(r.build.editors)
	delete(r.pending.edit.text)
	delete(r.request.edit.text)
	delete(r.edit.text)
	free(r, runtime.heap_allocator())
}

phrase :: #force_inline proc(s: ^Scene, name: Phrase) -> string {
	return string(s.words[name.start:name.end])
}

@(private)
remember :: proc(s: ^Scene, text: string) -> Phrase {
	i := len(s.words)
	append(&s.words, text)
	return {i32(i), i32(len(s.words))}
}

reader_frame :: proc(
	r: ^Reader, title: string, width, height, scale: f32,
	input: ^Input = nil,
) {
	// Editors can dispatch keys before drawing. First focus
	// the matching control, then offer its replacement to
	// that editor for one input batch. Reuse all three buffers.
	r.edit, r.request.edit = r.request.edit, r.edit
	if input != nil {
		input.replacement = nil
		if r.edit.reader != nil do input.replacement = &r.edit
	}
	sync.mutex_lock(&r.guard)
	r.request, r.pending = r.pending, Request{
		edit = {text = r.request.edit.text},
	}
	sync.mutex_unlock(&r.guard)
	// A request may have arrived after reader_frame, just before
	// the previous frame replaced the scene it was made against.
	if q := r.request; q.action != .None &&
	   (q.index >= len(r.public.items) || r.public.items[q.index].serial != q.serial) {
		r.request = {edit = {text = q.edit.text}}
	}
	r.last, r.next = 0, {}
	s := &r.build
	clear(&s.items)
	clear(&s.words)
	clear(&s.editors)
	s.focus, s.adjusted = 0, 0
	s.scale, s.scope, s.layer = scale, {}, 0
	name := remember(s, title)
	bounds := Rect{0, 0, width, height}
	append(&s.items,
		Accessible{role = .Application, title = name, bounds = bounds},
		Accessible{role = .Window, title = name, bounds = bounds},
	)
}

// Reuse the same identity rule both before a press and when
// exporting the next tree. A recycled slot is never an identity.
@(private)
same_item :: proc(s, old: ^Scene, i: int) -> bool {
	if i >= len(old.items) || s.scope != old.scope do return false
	n, p := &s.items[i], &old.items[i]
	return n.layer == p.layer && n.id == p.id && n.role == p.role &&
	       n.bounds == p.bounds && phrase(s, n.title) == phrase(old, p.title)
}

publish_reader :: proc(r: ^Reader) {
	s, old := &r.build, &r.public
	for i in 2..<len(s.items) {
		n := &s.items[i]
		if same_item(s, old, i) {
			n.serial = old.items[i].serial
			continue
		}
		r.serial += 1
		n.serial = r.serial
	}
	sync.mutex_lock(&r.guard)
	r.public, r.build = r.build, r.public
	sync.mutex_unlock(&r.guard)
}

// Content elsewhere can change while a control retains focus.
focus_changed :: proc(s, old: ^Scene) -> bool {
	i := s.focus
	return i != old.focus ||
	       i != 0 && s.items[i].serial != old.items[i].serial
}

// Widen whole percentages exactly. Keep the full resolution of
// other values, such as a position in a long recording.
accessible_level :: proc(level: f32, scale: f64 = 1) -> f64 {
	percent := int(level * 100 + 0.5)
	if f32(percent) / 100 == level {
		return f64(percent) * scale / 100
	}
	return f64(level) * scale
}

readable_action :: proc(n: Accessible) -> bool {
	return n.role >= .Button && n.role <= .Slider && !n.disabled
}

// Called on the window thread with guard held. The action
// takes the same route as a press in the next visible frame.
request :: proc(r: ^Reader, index: int, serial: u64, action: Read_Action, value := f32(0)) -> bool {
	if index < 2 || index >= len(r.public.items) do return false
	n := r.public.items[index]
	if n.serial != serial || !readable_action(n) do return false
	if action == .Set && n.role != .Slider do return false
	if r.pending.action == .Replace do return false
	if action == .Replace {
		e := editor(&r.public, index)
		if e == nil || !valid_replacement(e^, string(r.pending.edit.text[:])) do return false
	}
	r.pending = {
		serial = serial, index = index, action = action,
		value = value, edit = {text = r.pending.edit.text},
	}
	return true
}

editor :: proc(s: ^Scene, index: int) -> ^Reader_Editor {
	for e, i in s.editors do if e.index == index do return &s.editors[i]
	return nil
}

// Call immediately after the hit test. A recycled slot,
// hidden control or password must never accept a change.
read_editor :: proc(
	ctx: ^Frame, owner, buffer: rawptr, kind: Entry,
	limit: int, hex := false,
) {
	r := ctx.reader
	if r == nil || r.last == 0 || owner == nil || buffer == nil do return
	if kind == .Password || kind == .Read_Only || limit <= 0 {
		return
	}
	s, i := &r.build, r.last
	n := s.items[i]
	if n.disabled || n.role != .Field && n.role != .Search {
		return
	}
	e := Reader_Editor{i, uintptr(owner), uintptr(buffer), limit, kind, hex}
	append(&s.editors, e)
	q := &r.request
	if q.action != .Replace || q.index != i do return
	old := editor(&r.public, i)
	if old == nil || old^ != e || !same_item(s, &r.public, i) {
		return
	}
	q.edit.reader, q.edit.target = r, e
	ctx.animating = true
}

@(private)
onscreen :: proc(ctx: ^Frame, rect: Rect) -> Rect {
	r := rect
	if len(ctx.clips) > 0 do r = intersect_rect(r, ctx.clips[current_clip_idx(ctx)])
	r.x += ctx.origin.x
	r.y += ctx.origin.y
	return r
}

@(private)
reader_control :: proc(
	ctx: ^Frame, rect: Rect, id: u64, enabled: bool, state: ^Interaction,
) {
	r := ctx.reader
	d := r.next
	r.last, r.next = 0, {}
	bounds := onscreen(ctx, rect)
	if bounds.w < 1 || bounds.h < 1 do return
	s := &r.build
	i := len(s.items)
	r.last = i
	n := Accessible{
		role = d.role, layer = s.layer, bounds = bounds,
		id = d.key != 0 ? d.key : id,
		disabled = !enabled, toggle = d.toggle,
	}
	// A caption drawn afterwards can be read, but can't identify
	// an action retroactively. Only named controls are actionable.
	if d.title == {} do n.role = .Text
	n.title, n.value, n.caret, n.mark = d.title, d.value, i32(d.caret), i32(d.mark)
	append(&s.items, n)
	if !readable_action(n) do return
	if q := r.request; q.index == i && same_item(s, &r.public, i) {
		state.focused = true
		if q.action == .Press || n.role == .Field || n.role == .Search || n.role == .Password {
			state.pressed = true
		}
	}
	if d.focused || state.focused || state.pressed ||
	   s.focus == 0 && r.public.focus == i && same_item(s, &r.public, i) {
		s.focus = i
	}
}

description :: #force_inline proc(s: ^Scene, n: Accessible) -> string {
	if n.role == .Search || n.role == .Field || n.role == .Password do return ""
	return phrase(s, n.value)
}

@(private)
action_label :: proc(role: Role, text: string) -> string {
	if role == .Button {
		switch text {
		case "×": return "Close"
		case "←": return "Previous"
		case "→": return "Next"
		case "↑": return "Move up"
		case "↓": return "Move down"
		case "+": return "Increase"
		case "−": return "Decrease"
		}
	}
	return text
}

// Name the next pressable before it can act. A composite
// control can give its inner button a more specific label.
// A nonzero key identifies the underlying item independently
// of the keyboard ID, e.g. when a list changes underneath it.
describe :: proc(
	ctx: ^Frame, role: Role, title: string, checked := false,
	value := "", caret := 0, focused := false, mark := -1,
	key: u64 = 0, mixed := false,
) {
	r := ctx.reader
	if r == nil || title == "" do return
	n := &r.next
	if n.title != {} {
		// A composite may supply the field's label but cannot
		// make its password available as an ordinary value.
		if role == .Password {
			n.role, n.value, n.caret, n.mark = .Password, {}, 0, 0
		}
		return
	}
	n.role, n.focused = role, focused
	n.toggle = mixed ? .Mixed : checked ? .On : .Off
	n.key = key
	n.title = remember(&r.build, action_label(role, title))
	if role == .Password do return
	if value != "" do n.value = remember(&r.build, value)
	n.caret, n.mark = caret, mark < 0 ? caret : mark
}

// Editors which process keys after the hit test must report
// the resulting text and selection in this same frame.
read_edit :: proc(ctx: ^Frame, value: string, caret, mark: int, focused: bool) {
	r := ctx.reader
	if r == nil || r.last == 0 do return
	s := &r.build
	n := &s.items[r.last]
	if n.role != .Search && n.role != .Field do return
	if value != "" do n.value = remember(s, value)
	n.caret, n.mark = i32(caret), i32(mark)
	if focused && !n.disabled do s.focus = r.last
}

read_line :: proc(ctx: ^Frame, rect: Rect, value: string) {
	if value == "" do return
	bounds := onscreen(ctx, rect)
	if bounds.w <= 0 || bounds.h <= 0 do return
	r := ctx.reader
	s := &r.build
	if r.last > 0 {
		n := &s.items[r.last]
		if contains(n.bounds, bounds.x+bounds.w*0.5, bounds.y+bounds.h*0.5) {
			if n.title == {} do n.title = remember(s, action_label(n.role, value))
			return
		}
	}
	if len(s.items) > 2 {
		prev := s.items[len(s.items)-1]
		if prev.role == .Text && phrase(s, prev.title) == value &&
		   contains(prev.bounds, bounds.x+bounds.w/2, bounds.y+bounds.h/2) {
			return
		}
	}
	title := remember(s, value)
	append(&s.items, Accessible{role = .Text, layer = s.layer, bounds = bounds, title = title})
}

// Inform a screen reader of a controller ring or a custom
// keyboard focus. The innermost visible control takes priority.
read_focus :: proc(ctx: ^Frame, rect: Rect) {
	r := ctx.reader
	if r == nil do return
	s := &r.build
	x := rect.x + ctx.origin.x + rect.w/2
	y := rect.y + ctx.origin.y + rect.h/2
	#reverse for n, i in s.items {
		if readable_action(n) && contains(n.bounds, x, y) {
			s.focus = i
			return
		}
	}
}

read_slider :: proc(
	ctx: ^Frame, bounds: Rect, value: ^f32, id: u64 = 0,
) -> bool {
	r := ctx.reader
	state: Interaction
	describe(ctx, .Slider, "Level")
	reader_control(ctx, bounds, id, true, &state)
	if r.last == 0 do return false
	if state.focused && id != 0 do ctx.focus = id
	if !state.focused || r.request.action != .Set do return false
	value^ = clamp(r.request.value, 0, 1)
	return true
}

// Playback advances on its own. Update the value every frame,
// but only announce a change the listener made.
read_level :: proc(
	ctx: ^Frame, level: f32, focused, adjusted: bool,
) {
	r := ctx.reader
	if r.last == 0 do return
	s := &r.build
	s.items[r.last].level = level
	// A later Tab in the same input batch has already moved focus.
	if focused || adjusted && ctx.tab_count == 0 do s.focus = r.last
	if adjusted do s.adjusted = r.last
}

read_level_text :: proc(ctx: ^Frame, value: string) {
	r := ctx.reader
	if r.last == 0 do return
	s := &r.build
	s.items[r.last].value = remember(s, value)
}

// Non-client window controls have their own desktop shortcuts
// and never join a page's Tab or controller order.
read_button :: proc(ctx: ^Frame, area: Rect, title: string, enabled := true) -> bool {
	if ctx.reader == nil do return false
	state: Interaction
	describe(ctx, .Button, title)
	reader_control(ctx, area, 0, enabled, &state)
	return state.pressed
}

read_progress :: proc(ctx: ^Frame, area: Rect, level: f32) {
	s := &ctx.reader.build
	bounds := onscreen(ctx, area)
	if bounds.w <= 0 || bounds.h <= 0 do return
	n := Accessible{bounds = bounds, role = .Progress, layer = s.layer, level = level}
	n.title = remember(s, "Progress")
	append(&s.items, n)
}
