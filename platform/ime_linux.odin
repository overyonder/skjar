package platform

import "base:runtime"
import "core:unicode/utf8"
import x "vendor:x11/xlib"

@(private)
Wayland_IME :: struct {
	manager, id:     u32,
	entered:         bool,
	target, active:  uintptr,
	password:        bool,
	preedit, commit: [dynamic]u8,
	marked:          bool,
}

// A custom editor can identify the focused field with any stable,
// nonzero ID. No surrounding text ever leaves the application.
text_input :: proc(
	win: ^Window,
	target: uintptr,
	password := false,
) {
	ime := &win.native.ime
	if ime.id == 0 || (ime.target == target && ime.password == password) do return
	ime.target, ime.password = target, password
	if ime.entered do update_text_input(win)
}

@(private)
composition :: proc(win: ^Window, value: string) {
	if win.listener == nil do return
	win.listener(win, Composition{value})
	win.needs_redraw = true
}

@(private)
reset_preedit :: proc(win: ^Window) {
	ime := &win.native.ime
	if ime.marked do composition(win, "")
	ime.marked = false
	clear(&ime.preedit)
	clear(&ime.commit)
}

@(private)
update_text_input :: proc(win: ^Window) {
	w, ime := &win.native.wire, &win.native.ime
	if ime.active != 0 {
		wl_send_words(w, ime.id, 2, nil) // disable
		wl_send_words(w, ime.id, 7, nil) // commit
		reset_preedit(win)
	}
	ime.active = ime.target
	if ime.target == 0 do return
	wl_send_words(w, ime.id, 1, nil) // enable
	if ime.password {
		// hidden_text | sensitive_data, password
		wl_send_words(w, ime.id, 5, []u32{0xc0, 8})
	}
	wl_send_words(w, ime.id, 7, nil)
}

// text-input-v3 changes take effect as a unit on done. The compositor
// receives no surrounding text, so it cannot request edits to that text.
@(private)
text_input_event :: proc(
	win: ^Window,
	opcode: u32,
	payload: []u8,
) {
	ime := &win.native.ime
	off := 0
	switch opcode {
	case 0:
		// enter
		surface, ok := wl_read_u32(payload, &off)
		if !ok || surface != win.native.surface_id do return
		ime.entered = true
		update_text_input(win)
	case 1:
		// leave
		ime.entered, ime.active = false, 0
		reset_preedit(win)
	case 2, 3:
		// preedit_string, commit_string
		if ime.active == 0 do return
		value, ok := wl_read_string(payload, &off)
		if !ok || !utf8.valid_string(value) do return
		dst := &ime.preedit if opcode == 2 else &ime.commit
		clear(dst)
		append(dst, ..transmute([]u8)value)
	case 5:
		// done
		if ime.active == 0 do return
		if ime.marked do composition(win, "")
		commit_text(win, string(ime.commit[:]))
		ime.marked = len(ime.preedit) != 0
		if ime.marked do composition(win, string(ime.preedit[:]))
		clear(&ime.commit)
		clear(&ime.preedit)
	}
}

// Keep the desktop's normal input context unless the application
// requests typed events and the input method supports callbacks.
@(private)
listen_x11 :: proc(win: ^Window) {
	n := &win.native.x11
	if n.im == nil do return
	styles: ^x.XIMStyles
	if XGetIMValues(n.im, cstring("queryInputStyle"), &styles, rawptr(nil)) != nil || styles == nil do return
	defer x.Free(styles)
	PREEDIT_CALLBACKS :: 2
	style := x.XIMStyle(PREEDIT_CALLBACKS | x.XIMStatusNothing)
	ok := false
	for s in styles.supported_styles[:styles.count_styles] do if s == style do ok = true
	if !ok do return
	start := x.XIMCallback{win, x.XIMProc(xim_start)}
	done := x.XIMCallback{win, xim_done}
	draw := x.XIMCallback{win, xim_draw}
	caret := x.XIMCallback{win, xim_caret}
	callbacks := x.VaCreateNestedList(
		0,
		cstring("preeditStartCallback"),
		&start,
		cstring("preeditDoneCallback"),
		&done,
		cstring("preeditDrawCallback"),
		&draw,
		cstring("preeditCaretCallback"),
		&caret,
		rawptr(nil),
	)
	if callbacks == nil do return
	defer x.Free(rawptr(callbacks))
	ic := x.CreateIC(
		n.im,
		x.XNInputStyle,
		style,
		x.XNClientWindow,
		n.window,
		x.XNFocusWindow,
		n.window,
		x.XNPreeditAttributes,
		callbacks,
		rawptr(nil),
	)
	if ic == nil do return
	if n.ic != nil do XDestroyIC(n.ic)
	n.ic = ic
	if win.focused do x.SetICFocus(ic)
}

@(private)
xim_start :: proc "c" (_: x.XIM, user, _: rawptr) -> i32 {
	context = runtime.default_context()
	clear(&(^Window)(user).native.x11.preedit)
	return -1 // no fixed character limit
}

@(private)
xim_done :: proc "c" (_: x.XIM, user, _: rawptr) {
	context = runtime.default_context()
	win := (^Window)(user)
	clear(&win.native.x11.preedit)
	composition(win, "")
}

@(private)
xim_caret :: proc "c" (_: x.XIM, _, _: rawptr) {}

// XIM describes a replacement in character offsets, not UTF-8 bytes.
// Preserve the untouched prefix and suffix when a syllable changes.
@(private)
xim_draw :: proc "c" (_: x.XIM, user, data: rawptr) {
	context = runtime.default_context()
	win := (^Window)(user)
	if data == nil || win.listener == nil do return
	change := (^x.XIMPreeditDrawCallbackStruct)(data)
	buf := &win.native.x11.preedit
	pos := clamp(int(change.chg_first), 0, len(buf))
	end := min(len(buf), pos + max(0, int(change.chg_length)))
	replacement: []rune
	if text := change.text; text != nil {
		if text.string.multi_byte == nil do return // feedback alone
		if text.encoding_is_wchar {
			replacement = text.string.wide_char[:text.length]
		} else {
			value := string(cstring(text.string.multi_byte))
			replacement = utf8.string_to_runes(
				value,
				context.temp_allocator,
			)
		}
	}
	old := len(buf)
	next := pos + len(replacement)
	length := next + old - end
	if length > old do resize(buf, length)
	copy(buf^[next:length], buf^[end:old])
	copy(buf^[pos:next], replacement)
	if length < old do resize(buf, length)
	value := utf8.runes_to_string(
		buf^[:],
		context.temp_allocator,
	)
	composition(win, value)
}
