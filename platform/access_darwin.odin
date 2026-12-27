package platform

import "../headless"
import "base:intrinsics"
import CG "core:sys/darwin/CoreGraphics"
import Foundation "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "vendor:darwin/AppKit"

// VoiceOver asks the content view for its children. AppKit
// serializes these callbacks with our draw calls on the main thread.
@(private)
AX_Item :: struct {
	win:   ^Window,
	index: int,
	serial: u64,
}

@(private)
register_access :: proc(cls: ObjC.Class) {
	view_method(cls, "isAccessibilityElement", auto_cast mac_no, "B@:")
	view_method(cls, "accessibilityChildren", auto_cast ax_children, "@@:")
	view_method(cls, "accessibilityFocusedUIElement", auto_cast ax_focus, "@@:")
	view_method(cls, "accessibilityHitTest:", auto_cast ax_hit, "@@:{CGPoint=dd}")
}

@(private)
ax_class :: proc(role: headless.Role) -> ObjC.Class {
	name: cstring = "SkjarAXLabel"
	control := role >= .Button && role <= .Slider
	if control do name = role == .Slider ? "SkjarAXSlider" : "SkjarAXControl"
	if cls := ObjC.objc_lookUpClass(name); cls != nil do return cls
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSAccessibilityElement"), name, 0)
	view_method(cls, "accessibilityFrame", auto_cast ax_frame, "{CGRect={CGPoint=dd}{CGSize=dd}}@:")
	if control {
		view_method(cls, "isAccessibilityFocused", auto_cast ax_focused, "B@:")
		view_method(cls, "setAccessibilityFocused:", auto_cast ax_set_focus, "v@:B")
		if role == .Slider {
			view_method(cls, "accessibilityPerformIncrement", auto_cast ax_increment, "B@:")
			view_method(cls, "accessibilityPerformDecrement", auto_cast ax_decrement, "B@:")
		} else {
			view_method(cls, "accessibilityPerformPress", auto_cast ax_press, "B@:")
		}
	}
	ObjC.objc_registerClassPair(cls)
	return cls
}

@(private)
ax_children :: proc "c" (view: ObjC.id, _: ObjC.SEL) -> ^Foundation.MutableArray {
	win := owner(view)
	if win == nil do return nil
	context = win.native.ctx
	if win.native.access == nil {
		win.native.access = Foundation.MutableArray.alloc()->initWithCapacity(32)
		win.reader = headless.new_reader()
		win.needs_redraw = true
	}
	return win.native.access
}

@(private)
ax_child :: proc "contextless" (win: ^Window, i: int) -> ObjC.id {
	a := win.native.access
	if i < 2 || a == nil || i-2 >= int(a->count()) do return nil
	return a->objectAtIndex(Foundation.UInteger(i-2))
}

@(private)
ax_focus :: proc "c" (view: ObjC.id, sel: ObjC.SEL) -> ObjC.id {
	if ax_children(view, sel) == nil do return nil
	win := owner(view)
	return ax_child(win, win.reader.public.focus)
}

@(private)
ax_hit :: proc "c" (view: ObjC.id, sel: ObjC.SEL, point: CG.Point) -> ObjC.id {
	if ax_children(view, sel) == nil do return nil
	win := owner(view)
	context = win.native.ctx
	n := &win.native
	loc := n.view->convertPoint_fromView(n.window->convertPointFromScreen(point), nil)
	s := &win.reader.public
	#reverse for item, i in s.items {
		if headless.contains(item.bounds, f32(loc.x)/s.scale, f32(loc.y)/s.scale) do return ax_child(win, i)
	}
	return nil
}

@(private)
ax_info :: proc "contextless" (obj: ObjC.id) -> ^AX_Item {
	return (^AX_Item)(ObjC.object_getIndexedIvars(obj))
}

@(private)
ax_frame :: proc "c" (obj: ObjC.id, _: ObjC.SEL) -> NS.Rect {
	a := ax_info(obj)
	if a.win == nil do return {}
	s := &a.win.reader.public
	if a.index >= len(s.items) do return {}
	b := s.items[a.index].bounds
	rect := NS.Rect{
		origin = {f64(b.x*s.scale), f64(b.y*s.scale)},
		size = {f64(b.w*s.scale), f64(b.h*s.scale)},
	}
	n := &a.win.native
	return n.window->convertRectToScreen(n.view->convertRect_toView(rect, nil))
}

@(private)
ax_request :: proc "contextless" (obj: ObjC.id, act: headless.Read_Action, delta := f32(0)) -> bool {
	a := ax_info(obj)
	win := a.win
	if win == nil || a.index >= len(win.reader.public.items) do return false
	context = win.native.ctx
	value := win.reader.public.items[a.index].level + delta
	if !headless.request(win.reader, a.index, a.serial, act, value) do return false
	win.needs_redraw = true
	return true
}

@(private)
ax_focused :: proc "c" (obj: ObjC.id, _: ObjC.SEL) -> bool {
	a := ax_info(obj)
	return a.win != nil && a.win.focused && a.win.reader.public.focus == a.index
}

@(private)
ax_set_focus :: proc "c" (obj: ObjC.id, _: ObjC.SEL, yes: bool) {
	if yes do ax_request(obj, .Focus)
}

@(private)
ax_increment :: proc "c" (obj: ObjC.id, _: ObjC.SEL) -> bool {return ax_request(obj, .Set, 0.05)}

@(private)
ax_decrement :: proc "c" (obj: ObjC.id, _: ObjC.SEL) -> bool {return ax_request(obj, .Set, -0.05)}

@(private)
ax_press :: proc "c" (obj: ObjC.id, _: ObjC.SEL) -> bool {return ax_request(obj, .Press)}

@(private)
ax_role :: proc(role: headless.Role) -> ^NS.String {
	switch role {
	case .Application, .Window: return NS.AccessibilityGroupRole
	case .Text: return NS.AccessibilityStaticTextRole
	case .Button: return NS.AccessibilityButtonRole
	case .Check: return NS.AccessibilityCheckBoxRole
	case .Radio, .Tab: return NS.AccessibilityRadioButtonRole
	case .Link: return NS.AccessibilityLinkRole
	case .Field, .Password, .Search: return NS.AccessibilityTextFieldRole
	case .Slider: return NS.AccessibilitySliderRole
	case .Progress: return NS.AccessibilityProgressIndicatorRole
	case .Image: return NS.AccessibilityImageRole
	}
	return nil
}

@(private)
ax_clear :: proc(win: ^Window, start: int) {
	a := win.native.access
	for i := int(a->count())+1; i >= start; i -= 1 {
		o := ax_child(win, i)
		ax_info(o).win = nil
		(^NS.AccessibilityElement)(o)->setAccessibilityParent(nil)
		a->removeLastObject()
	}
}

@(private)
close_access :: proc(win: ^Window) {
	if win.native.access == nil do return
	ax_clear(win, 2)
	win.native.access->release()
	win.native.access = nil
}

publish_access :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	a := win.native.access
	if a == nil do return
	s, old := &win.reader.public, &win.reader.build
	kept := min(len(s.items), len(old.items))
	for i in 2..<kept {
		if s.items[i].serial != old.items[i].serial {
			kept = i
			break
		}
	}
	changed := kept != len(old.items) || kept != len(s.items)
	if kept < len(old.items) do ax_clear(win, max(2, kept))
	for i in 2..<len(s.items) {
		n := s.items[i]
		variant := i >= kept
		el: ^NS.AccessibilityElement
		prev: headless.Accessible
		if variant {
			obj := ObjC.class_createInstance(ax_class(n.role), size_of(AX_Item))
			el = (^NS.AccessibilityElement)(obj)
			el = el->init()
			ax_info(el)^ = {win, i, n.serial}
			el->setAccessibilityElement(true)
			el->setAccessibilityParent(win.native.view)
			el->setAccessibilityRole(ax_role(n.role))
			if n.role == .Search do el->setAccessibilitySubrole(NS.AccessibilitySearchFieldSubrole)
			if n.role == .Password do el->setAccessibilitySubrole(NS.AccessibilitySecureTextFieldSubrole)
			if n.role == .Slider || n.role == .Progress {
				el->setAccessibilityMinValue(Foundation.Number.numberWithDouble(0))
				el->setAccessibilityMaxValue(Foundation.Number.numberWithDouble(1))
			}
			a->addObject(el)
			el->release()
		} else {
			el = (^NS.AccessibilityElement)(ax_child(win, i))
			prev = old.items[i]
		}
		if variant || n.disabled != prev.disabled do el->setAccessibilityEnabled(!n.disabled)
		name := headless.phrase(s, n.title)
		if variant || name != headless.phrase(old, prev.title) {
			label := Foundation.to_ns_string(name)
			if n.role == .Text do el->setAccessibilityValue(label)
			else do el->setAccessibilityLabel(label)
			label->release()
			changed = true
		}
		value := headless.phrase(s, n.value)
		if variant || n.toggle != prev.toggle ||
		   n.level != prev.level || value != headless.phrase(old, prev.value) {
			#partial switch n.role {
			case .Check, .Radio, .Tab:
				el->setAccessibilityValue(Foundation.Number.numberWithInt(i32(n.toggle)))
			case .Slider, .Progress:
				level := headless.accessible_level(max(0, n.level))
				el->setAccessibilityValue(
					Foundation.Number.numberWithDouble(level),
				)
				if value != headless.phrase(old, prev.value) {
					if value != "" {
						text := Foundation.to_ns_string(value)
						el->setAccessibilityValueDescription(text)
						text->release()
					} else do el->setAccessibilityValueDescription(nil)
				}
			case .Field, .Search:
				content := Foundation.to_ns_string(value)
				el->setAccessibilityValue(content)
				content->release()
			case:
				if note := headless.description(s, n); note != "" {
					help := Foundation.to_ns_string(note)
					el->setAccessibilityHelp(help)
					help->release()
				} else if !variant do el->setAccessibilityHelp(nil)
			}
			if !variant && (n.role != .Slider ||
			   i == s.adjusted && i == s.focus) {
				NS.AccessibilityPostNotification(
					el, auto_cast NS.AccessibilityValueChangedNotification,
				)
			}
		}
		if (n.role == .Field || n.role == .Search) && (variant || n.caret != prev.caret || n.mark != prev.mark) {
			left := clamp(int(min(n.caret, n.mark)), 0, len(value))
			right := clamp(int(max(n.caret, n.mark)), left, len(value))
			start, count := 0, 0
			for ch in value[:left] do start += ch > 0xffff ? 2 : 1
			for ch in value[left:right] do count += ch > 0xffff ? 2 : 1
			el->setAccessibilitySelectedTextRange({Foundation.UInteger(start), Foundation.UInteger(count)})
			if !variant do NS.AccessibilityPostNotification(el, auto_cast NS.AccessibilitySelectedTextChangedNotification)
		}
	}
	if changed do NS.AccessibilityPostNotification(win.native.view, auto_cast NS.AccessibilityLayoutChangedNotification)
	if s.focus != 0 && headless.focus_changed(s, old) {
		NS.AccessibilityPostNotification(ax_child(win, s.focus), auto_cast NS.AccessibilityFocusedUIElementChangedNotification)
	}
}
