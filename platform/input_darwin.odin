#+private
package platform

import "../headless"
import "base:intrinsics"
import CG "core:sys/darwin/CoreGraphics"
import ObjC "core:sys/darwin/ObjectiveC"
import "core:unicode/utf8"
import NS "vendor:darwin/AppKit"

register_input :: proc(cls: ObjC.Class) {
	for name in ([13]cstring{"mouseMoved:", "mouseDragged:", "rightMouseDragged:", "otherMouseDragged:", "mouseEntered:", "mouseExited:", "mouseDown:", "mouseUp:", "rightMouseDown:", "rightMouseUp:", "otherMouseDown:", "otherMouseUp:", "scrollWheel:"}) {
		view_method(cls, name, auto_cast mac_pointer, "v@:@")
	}
	view_method(cls, "cursorUpdate:", auto_cast mac_cursor_update, "v@:@")
	for name in ([3]cstring{"keyDown:", "keyUp:", "flagsChanged:"}) do view_method(cls, name, auto_cast mac_key, "v@:@")
	view_method(
		cls,
		"doCommandBySelector:",
		auto_cast mac_command,
		"v@::",
	)
	view_method(
		cls,
		"draggingEntered:",
		auto_cast mac_drag,
		"Q@:@",
	)
	view_method(
		cls,
		"performDragOperation:",
		auto_cast mac_drop,
		"B@:@",
	)
	if p := ObjC.objc_getProtocol("NSTextInputClient"); p != nil do ObjC.class_addProtocol(cls, p)
	view_method(
		cls,
		"insertText:replacementRange:",
		auto_cast mac_insert,
		"v@:@{_NSRange=QQ}",
	)
	view_method(
		cls,
		"setMarkedText:selectedRange:replacementRange:",
		auto_cast mac_mark,
		"v@:@{_NSRange=QQ}{_NSRange=QQ}",
	)
	view_method(
		cls,
		"hasMarkedText",
		auto_cast mac_has_mark,
		"B@:",
	)
	view_method(cls, "unmarkText", auto_cast mac_unmark, "v@:")
	view_method(
		cls,
		"markedRange",
		auto_cast mac_marked_range,
		"{_NSRange=QQ}@:",
	)
	view_method(
		cls,
		"selectedRange",
		auto_cast mac_selection,
		"{_NSRange=QQ}@:",
	)
	view_method(
		cls,
		"validAttributesForMarkedText",
		auto_cast mac_attributes,
		"@@:",
	)
	view_method(
		cls,
		"characterIndexForPoint:",
		auto_cast mac_index,
		"Q@:{CGPoint=dd}",
	)
	view_method(
		cls,
		"attributedSubstringForProposedRange:actualRange:",
		auto_cast mac_substring,
		"@@:{_NSRange=QQ}^{_NSRange=QQ}",
	)
	view_method(
		cls,
		"firstRectForCharacterRange:actualRange:",
		auto_cast mac_candidate,
		"{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}",
	)
}

mac_register_drop :: proc(view: ^NS.View) {
	view->registerForDraggedTypes(
		NS.Array.arrayWithObject(NS.PasteboardTypeFileURL),
	)
	area := NS.TrackingArea.alloc()->initWithRect(
		{},
		{
			.MouseEnteredAndExited,
			.MouseMoved,
			.CursorUpdate,
			.InVisibleRect,
			.ActiveInKeyWindow,
		},
		view,
		nil,
	)
	view->addTrackingArea(area)
	area->release()
}

@(private)
apply_mac_cursor :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	cur: ^NS.Cursor
	switch win.cursor {
	case .Default:
		cur = NS.Cursor.arrowCursor()
	case .Pointer:
		cur = NS.Cursor.pointingHandCursor()
	case .Text:
		cur = NS.Cursor.IBeamCursor()
	case .Resize_EW:
		cur = NS.Cursor.resizeLeftRightCursor()
	case .Resize_NS:
		cur = NS.Cursor.resizeUpDownCursor()
	case .Resize_NWSE, .Resize_NESW:
		// AppKit shows its own pointer on the corners that it resizes.
		cur = NS.Cursor.arrowCursor()
	case .Move, .Grab:
		cur = NS.Cursor.openHandCursor()
	case .Grabbing:
		cur = NS.Cursor.closedHandCursor()
	case .Not_Allowed:
		cur = NS.Cursor.operationNotAllowedCursor()
	}
	if cur != nil do cur->set()
}

mac_cursor_update :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	_: ^NS.Event,
) {
	w := owner(self)
	if w == nil do return
	context = w.native.ctx
	apply_mac_cursor(w)
}

mac_pointer :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	event: ^NS.Event,
) {
	w := owner(self)
	if w == nil || w.input == nil do return
	context = w.native.ctx
	i := w.input
	p := w.native.view->convertPoint_fromView(
		event->locationInWindow(),
		nil,
	)
	i.mouse_x, i.mouse_y = f32(p.x), f32(p.y)
	i.mouse_inside =
		p.x >= 0 &&
		p.y >= 0 &&
		p.x < f64(w.width) &&
		p.y < f64(w.height)
	flags := event->modifierFlags()
	i.shift_down, i.command_down =
		.Shift in flags, .Command in flags
	i.ctrl_down, i.alt_down =
		.Control in flags, .Option in flags
	kind := event->type()
	if kind == .LeftMouseDown && mac_bar_press(w, event) do return
	#partial switch kind {
	case .LeftMouseDown, .LeftMouseUp:
		button_event(
			w,
			.Left,
			kind == .LeftMouseDown,
			i.command_down || i.ctrl_down,
		)
	case .RightMouseDown, .RightMouseUp:
		button_event(w, .Right, kind == .RightMouseDown, false)
	case .OtherMouseDown, .OtherMouseUp:
		if event->buttonNumber() == 2 do button_event(w, .Middle, kind == .OtherMouseDown, false)
	case .MouseEntered:
		apply_mac_cursor(w)
		motion_event(w)
	case .MouseExited:
		i.mouse_inside = false
		motion_event(w)
	case .ScrollWheel:
		i.direct_scroll = event->hasPreciseScrollingDeltas()
		units: f32 = i.direct_scroll ? -1 : -10
		scroll_event(
			w,
			{
				units * f32(event->scrollingDeltaX()),
				units * f32(event->scrollingDeltaY()),
			},
		)
	case:
		motion_event(w)
	}
}

mac_key_code :: proc(ch: rune) -> headless.Key {
	switch ch {
	case 27:
		return .Escape
	case NS.EnterCharacter, NS.CarriageReturnCharacter, 10:
		return .Enter
	case NS.TabCharacter, NS.BackTabCharacter:
		return .Tab
	case NS.BackspaceCharacter, NS.DeleteCharacter:
		return .Backspace
	case NS.DeleteFunctionKey:
		return .Delete
	case NS.InsertFunctionKey:
		return .Insert
	case NS.HomeFunctionKey:
		return .Home
	case NS.EndFunctionKey:
		return .End
	case NS.PageUpFunctionKey:
		return .Page_Up
	case NS.PageDownFunctionKey:
		return .Page_Down
	case NS.LeftArrowFunctionKey:
		return .Left
	case NS.RightArrowFunctionKey:
		return .Right
	case NS.UpArrowFunctionKey:
		return .Up
	case NS.DownArrowFunctionKey:
		return .Down
	case NS.F1FunctionKey ..= NS.F24FunctionKey:
		return headless.Key(
			int(headless.Key.F1) + int(ch) - NS.F1FunctionKey,
		)
	}
	return character_key(ch)
}

mac_key :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	event: ^NS.Event,
) {
	w := owner(self)
	if w == nil || w.input == nil do return
	context = w.native.ctx
	flags := event->modifierFlags()
	keys :: [4]headless.Key{.Shift, .Ctrl, .Alt, .Command}
	masks := [4]NS.EventModifierFlag {
		.Shift,
		.Control,
		.Option,
		.Command,
	}
	for k, i in keys {
		down := masks[i] in flags
		if down != (k in w.input.keys_held) do key_event(w, k, down)
	}
	if event->type() == .FlagsChanged do return
	unmodified := event->charactersIgnoringModifiers()
	ch: rune
	if unmodified != nil && unmodified->length() != 0 do ch, _ = utf8.decode_rune_in_string(unmodified->odinString())
	k := mac_key_code(ch)
	if event->type() == .KeyUp {
		key_event(w, k, false)
		return
	}
	// A composing input method gets first refusal on Return and arrows.
	if w.native.marked == nil do key_event(w, k, true, event->isARepeat())
	if .Command in flags || .Control in flags {
		#partial switch k {
		case .Plus:  w.input.zoom_steps += 1
		case .Minus: w.input.zoom_steps -= 1
		case .Num0:  w.input.zoom_reset, w.input.zoom_steps = true, 0
		}
	}
	if .Command in flags {
		if k == .W || k == .Q do close_request(w)
		return
	}
	w.native.view->interpretKeyEvents(
		NS.Array.arrayWithObject(event),
	)
}

// Command selectors already have a Key_Down in the ordered input stream.
mac_command :: proc "c" (
	_: ObjC.id,
	_: ObjC.SEL,
	_: ObjC.SEL,
) {}

plain_string :: proc "contextless" (
	value: ObjC.id,
) -> ^NS.String {
	if intrinsics.objc_send(bool, (^NS.String)(value), "isKindOfClass:", intrinsics.objc_find_class("NSAttributedString")) do return (^NS.AttributedString)(value)->string()
	return (^NS.String)(value)
}

mac_insert :: proc "c" (
	self: ObjC.id,
	sel: ObjC.SEL,
	value: ObjC.id,
	_: NS.Range,
) {
	w := owner(self)
	if w == nil do return
	context = w.native.ctx
	mac_unmark(self, sel)
	text := plain_string(value)->odinString()
	if len(text) > 0 && text[0] >= 32 && text[0] != 127 do commit_text(w, text)
}

mac_has_mark :: proc "c" (self: ObjC.id, _: ObjC.SEL) -> bool {
	w := owner(self)
	return w != nil && w.native.marked != nil
}

mac_mark :: proc "c" (
	self: ObjC.id,
	sel: ObjC.SEL,
	value: ObjC.id,
	selection, _: NS.Range,
) {
	w := owner(self)
	if w == nil do return
	context = w.native.ctx
	s := plain_string(value)
	if s->length() == 0 {
		mac_unmark(self, sel)
		return
	}
	new_mark := NS.String.alloc()->initWithString(s)
	if w.native.marked != nil do w.native.marked->release()
	w.native.marked, w.native.selection = new_mark, selection
	w.needs_redraw = true
	if w.listener != nil do w.listener(w, Composition{new_mark->odinString()})
}

mac_unmark :: proc "c" (self: ObjC.id, _: ObjC.SEL) {
	w := owner(self)
	if w == nil || w.native.marked == nil do return
	context = w.native.ctx
	w.native.marked->release()
	w.native.marked, w.native.selection = nil, {}
	w.needs_redraw = true
	if w.listener != nil do w.listener(w, Composition{})
}

mac_marked_range :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
) -> NS.Range {
	if w := owner(self); w != nil && w.native.marked != nil do return {0, w.native.marked->length()}
	return {NS.NotFound, 0}
}

mac_selection :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
) -> NS.Range {
	if w := owner(self); w != nil do return w.native.selection
	return {NS.NotFound, 0}
}

mac_attributes :: proc "c" (
	_: ObjC.id,
	_: ObjC.SEL,
) -> ^NS.Array {return NS.Array.array()}
mac_index      :: proc "c" (
	_: ObjC.id,
	_: ObjC.SEL,
	_: CG.Point,
) -> NS.UInteger {return NS.NotFound}
mac_substring  :: proc "c" (
	_: ObjC.id,
	_: ObjC.SEL,
	_: NS.Range,
	actual: ^NS.Range,
) -> ^NS.AttributedString {
	if actual != nil do actual^ = {NS.NotFound, 0}
	return nil
}

mac_candidate :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	range: NS.Range,
	actual: ^NS.Range,
) -> NS.Rect {
	w := owner(self)
	if w == nil do return {}
	if actual != nil do actual^ = range
	pos := NS.Rect {
		size = {1, 18},
	}
	if w.input != nil do pos.origin = {f64(w.input.mouse_x), f64(w.input.mouse_y)}
	return(
		w.native.window->convertRectToScreen(
			w.native.view->convertRect_toView(pos, nil),
		) \
	)
}

mac_drag :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	_: ^NS.DraggingInfo,
) -> NS.DragOperation {
	if w := owner(self); w != nil && w.listener != nil do return {.Copy}
	return {}
}

mac_drop :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	drag: ^NS.DraggingInfo,
) -> bool {
	w := owner(self)
	if w == nil || w.listener == nil do return false
	context = w.native.ctx
	classes := NS.Array.arrayWithObject(
		ObjC.id(intrinsics.objc_find_class("NSURL")),
	)
	items := drag->draggingPasteboard()->readObjectsForClasses(
		classes,
		nil,
	)
	if items == nil || items->count() == 0 do return false
	paths := make([]string, int(items->count()))
	defer delete(paths)
	count := 0
	for i in 0 ..< len(paths) {
		url := (^NS.URL)(items->objectAtIndex(NS.UInteger(i)))
		if url->isFileURL() {
			paths[count] = url->path()->odinString()
			count += 1
		}
	}
	if count == 0 do return false
	w.listener(w, Files_Dropped{paths[:count]})
	w.needs_redraw = true
	return true
}
