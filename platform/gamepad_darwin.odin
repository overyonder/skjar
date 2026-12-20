package platform

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import NS "vendor:darwin/AppKit"
import GC "vendor:darwin/GameController"

// GameController delivers hotplug notifications and value changes on
// the main queue. A controller has one handler, even with many windows.
Gamepads :: struct {
	window:     ^Window,
	next:       ^Gamepads,
	stream:     Pad_Stream,
	background: bool,
	centre:     bool,
}

@(private)
Mac_Pad :: struct {
	pad:   ^GC.Controller,
	slot:  int,
	input: Pad_Input,
}

@(private)
pads: struct {
	ctx:                     runtime.Context,
	first:                   ^Gamepads,
	devices:                 [dynamic]Mac_Pad,
	connected, disconnected: ^NS.ObjectProtocol,
	next_slot:               int,
	background:              bool,
}

@(private)
mac_layout :: proc(c: ^GC.Controller) -> Pad_Layout {
	kind := c->productCategory()
	if kind->isEqualToString(GC.ProductCategoryXboxOne) do return .Xbox
	if kind->isEqualToString(GC.ProductCategoryDualSense) do return .DualSense
	if kind->isEqualToString(GC.ProductCategoryDualShock4) do return .DualShock
	if strings.contains(kind->odinString(), "Switch") ||
	   strings.contains(
		   c->vendorName()->odinString(),
		   "Nintendo",
	   ) {
		return .Switch
	}
	return .Generic
}

@(private)
mac_stick :: proc(stick: ^GC.ControllerDirectionPad) -> [2]f32 {
	return {stick->xAxis()->value(), -stick->yAxis()->value()}
}

@(private)
mac_report :: proc(
	c: ^GC.Controller,
	layout: Pad_Layout,
	previous: Pad_Input,
) -> (
	next: Pad_Input,
) {
	next.layout = layout
	dpad: ^GC.ControllerDirectionPad
	if g := c->extendedGamepad(); g != nil {
		dpad = g->dpad()
		if g->buttonA()->isPressed() do next.held += {.South}
		if g->buttonB()->isPressed() do next.held += {.East}
		if g->buttonY()->isPressed() do next.held += {.North}
		if g->buttonX()->isPressed() do next.held += {.West}
		if g->leftShoulder()->isPressed() do next.held += {.Previous}
		if g->rightShoulder()->isPressed() do next.held += {.Next}
		if g->buttonOptions()->isPressed() do next.held += {.Select}
		if g->buttonMenu()->isPressed() do next.held += {.Start}
		if g->leftThumbstickButton()->isPressed() do next.held += {.Left_Stick}
		if g->rightThumbstickButton()->isPressed() do next.held += {.Right_Stick}
		next.left_stick = mac_stick(g->leftThumbstick())
		next.right_stick = mac_stick(g->rightThumbstick())
		next.triggers = {
			g->leftTrigger()->value(),
			g->rightTrigger()->value(),
		}
		next.held += pad_axis(
			i64(next.left_stick.x * 32768),
			32768,
			.Left,
			.Right,
			previous.held,
		)
		next.held += pad_axis(
			i64(next.left_stick.y * 32768),
			32768,
			.Up,
			.Down,
			previous.held,
		)
		for value, i in next.triggers {
			button: Pad_Button =
				i == 0 ? .Left_Trigger : .Right_Trigger
			if value > (button in previous.held ? 0.4 : 0.6) do next.held += {button}
			next.scroll[i] = pad_scroll(
				i64(next.right_stick[i] * 32768),
				32768,
			)
		}
	} else if g := c->microGamepad(); g != nil {
		dpad = g->dpad()
		if g->buttonA()->isPressed() do next.held += {.South}
		if g->buttonX()->isPressed() do next.held += {.West}
		if g->buttonMenu()->isPressed() do next.held += {.Start}
	} else {
		return
	}
	if dpad->up()->isPressed() do next.held += {.Up}
	if dpad->down()->isPressed() do next.held += {.Down}
	if dpad->left()->isPressed() do next.held += {.Left}
	if dpad->right()->isPressed() do next.held += {.Right}
	next.connected = true
	if previous.connected do next.pressed = next.held - previous.held
	return
}

@(private)
mac_publish :: proc(slot: int, report: Pad_Input, claim: bool) {
	for p := pads.first; p != nil; p = p.next {
		if !p.window.focused && !p.background do continue
		if publish_report(&p.stream, slot, report, claim) do wake_window(p.window)
	}
}

@(private)
mac_pad_changed :: proc(c: ^GC.Controller) {
	for &item in pads.devices {
		if item.pad != c do continue
		prev := item.input
		next := mac_report(c, prev.layout, prev)
		claim :=
			next.pressed != {} ||
			pad_moved(prev.axes, next.axes) ||
			next.scroll != {} && next.scroll != prev.scroll
		item.input = next
		item.input.pressed = {}
		mac_publish(item.slot, next, claim)
		return
	}
}

@(private)
mac_extended :: proc "c" (
	gamepad: ^GC.ExtendedGamepad,
	_: ^GC.ControllerElement,
) {
	if pads.first == nil do return
	context = pads.ctx
	mac_pad_changed(gamepad->controller())
}

@(private)
mac_micro :: proc "c" (
	gamepad: ^GC.MicroGamepad,
	_: ^GC.ControllerElement,
) {
	if pads.first == nil do return
	context = pads.ctx
	mac_pad_changed(gamepad->controller())
}

@(private)
mac_connect :: proc(c: ^GC.Controller) {
	for item in pads.devices {
		if item.pad == c do return
	}
	if g := c->extendedGamepad(); g != nil {
		g->setValueChangedHandler(
			intrinsics.objc_block(mac_extended),
		)
	} else if g := c->microGamepad(); g != nil {
		g->setValueChangedHandler(
			intrinsics.objc_block(mac_micro),
		)
	} else {
		return
	}
	c->retain()
	input := mac_report(c, mac_layout(c), {})
	slot := pads.next_slot
	pads.next_slot += 1
	append(&pads.devices, Mac_Pad{c, slot, input})
	mac_publish(slot, input, false)
}

@(private)
mac_remove :: proc(c: ^GC.Controller) {
	if g := c->extendedGamepad(); g != nil {
		g->setValueChangedHandler(nil)
	} else if g := c->microGamepad(); g != nil {
		g->setValueChangedHandler(nil)
	}
	c->release()
}

@(private)
mac_connected :: proc "c" (note: ^NS.Notification) {
	if pads.first == nil do return
	context = pads.ctx
	mac_connect((^GC.Controller)(note->object()))
}

@(private)
mac_disconnected :: proc "c" (note: ^NS.Notification) {
	if pads.first == nil do return
	context = pads.ctx
	for item, i in pads.devices {
		if item.pad != (^GC.Controller)(note->object()) do continue
		mac_remove(item.pad)
		unordered_remove(&pads.devices, i)
		mac_publish(item.slot, {}, false)
		if len(pads.devices) > 0 do mac_publish(pads.devices[0].slot, pads.devices[0].input, false)
		return
	}
}

@(private)
mac_background :: proc() {
	enabled := pads.background
	for p := pads.first; p != nil; p = p.next do enabled |= p.background
	if enabled != GC.Controller.shouldMonitorBackgroundEvents() do GC.Controller.setShouldMonitorBackgroundEvents(enabled)
}

read_gamepads :: proc(
	p: ^Gamepads,
	win: ^Window,
	enabled: bool,
	background := false,
) -> Pad_Input {
	if !enabled || !win.focused && !background {
		close_gamepads(p)
		return {}
	}
	if p.window == nil {
		NS.scoped_autoreleasepool()
		p.window, p.next, p.background =
			win, pads.first, background
		pads.first = p
		if p.next == nil {
			pads.ctx = context
			pads.background =
				GC.Controller.shouldMonitorBackgroundEvents()
			center := NS.NotificationCenter.defaultCenter()
			pads.connected = center->addObserverForName(
				GC.ControllerDidConnectNotification,
				nil,
				nil,
				intrinsics.objc_block(mac_connected),
			)
			pads.disconnected = center->addObserverForName(
				GC.ControllerDidDisconnectNotification,
				nil,
				nil,
				intrinsics.objc_block(mac_disconnected),
			)
			devices := GC.Controller.controllers()
			for i in 0 ..< devices->count() do mac_connect(devices->objectAs(i, ^GC.Controller))
		} else if len(pads.devices) != 0 {
			publish_report(
				&p.stream,
				pads.devices[0].slot,
				pads.devices[0].input,
				false,
			)
		}
		p.centre = p.stream.input.scroll != {}
		mac_background()
	} else if p.background != background {
		p.background = background
		mac_background()
	}
	input := p.stream.input
	p.stream.input.pressed = {}
	if p.centre {
		p.centre = input.scroll != {}
		input.scroll = {}
	}
	return input
}

close_gamepads :: proc(p: ^Gamepads) {
	if p.window == nil do return
	NS.scoped_autoreleasepool()
	ptr := &pads.first
	for ptr^ != p do ptr = &ptr^.next
	ptr^ = p.next
	p^ = {}
	mac_background()
	if pads.first != nil do return
	center := NS.NotificationCenter.defaultCenter()
	center->removeObserver(auto_cast pads.connected)
	center->removeObserver(auto_cast pads.disconnected)
	for item in pads.devices do mac_remove(item.pad)
	delete(pads.devices)
	pads = {}
}
