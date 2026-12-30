package platform

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import "core:time"
import Foundation "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "vendor:darwin/AppKit"

// AppKit dispatches on the main thread. The content view is also the
// window delegate and first responder. Its one extra word points straight
// to the window, even when the event loop was entered for another window.
Native_Window :: struct {
	window:    ^NS.Window,
	view:      ^NS.View,
	ctx:       runtime.Context,
	minimized: bool,
	pixels:    [2]u32,
	wake:      u32,
	marked:    ^NS.String,
	selection: NS.Range,
	marquee:   Marquee_Output,
	notice:    Notice,
	access:    ^Foundation.MutableArray,
	forward:   time.Tick, // When it began to ask for the front
	asked:     time.Tick,
}

Native_Dispatcher :: struct {
	wake: u32,
}

@(private)
app_started: bool

@(private)
appkit :: proc() -> ^NS.Application {
	app := NS.Application.sharedApplication()
	if !app_started {
		app->setActivationPolicy(.Regular)
		app->finishLaunching()
		app_started = true
	}
	return app
}

@(private)
owner :: #force_inline proc "contextless" (
	view: ObjC.id,
) -> ^Window {
	return (^^Window)(ObjC.object_getIndexedIvars(view))^
}

@(private)
geometry :: proc(win: ^Window) {
	n := &win.native
	scale := n.window->backingScaleFactor()
	frame := n.view->bounds()
	size := frame.size
	back := n.view->convertRectToBacking(frame).size
	resolution := [2]u32 {
		u32(back.width + 0.5),
		u32(back.height + 0.5),
	}
	points := [2]u32 {
		u32(size.width + 0.5),
		u32(size.height + 0.5),
	}
	minimized :=
		n.window->isMiniaturized() ||
		resolution.x == 0 ||
		resolution.y == 0
	factor := u32(scale * SCALE_UNIT + 0.5)
	if n.pixels == resolution && n.minimized == minimized && win.scale == factor && win.width == points.x && win.height == points.y do return
	n.minimized, n.pixels = minimized, resolution
	win.width, win.height, win.scale =
		points.x, points.y, factor
	resized(win)
}

@(private)
appearance :: proc(win: ^Window) {
	style := win.native.view->effectiveAppearance()
	name := style->name()->odinString()
	win.appearance.scheme =
		strings.contains(name, "Dark") ? .Dark : .Light
	win.needs_redraw = true
}

@(private)
mac_change :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	_: ^NS.Notification,
) {
	w := owner(self)
	if w == nil do return
	context = w.native.ctx
	geometry(w)
	w.needs_redraw = true
}

@(private)
mac_focus :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	_: ^NS.Notification,
) {
	w := owner(self)
	if w == nil do return
	context = w.native.ctx
	keyboard_focus(w, w.native.window->isKeyWindow())
}

@(private)
mac_fullscreen :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	_: ^NS.Notification,
) {
	w := owner(self)
	if w == nil do return
	context = w.native.ctx
	w.fullscreen = .FullScreen in w.native.window->styleMask()
	if w.frame.on do w.frame.inset = w.fullscreen ? 0 : MAC_BUTTONS
	geometry(w)
}

@(private)
mac_appearance :: proc "c" (self: ObjC.id, _: ObjC.SEL) {
	w := owner(self)
	if w == nil do return
	context = w.native.ctx
	appearance(w)
}

@(private)
mac_close :: proc "c" (
	self: ObjC.id,
	_: ObjC.SEL,
	_: ^NS.Window,
) -> bool {
	if w := owner(self); w != nil {
		context = w.native.ctx
		close_request(w)
	}
	// Keep the underlying view alive until the application accepts.
	return false
}

@(private)
mac_yes :: proc "c" (_: ObjC.id, _: ObjC.SEL) -> bool {return(
		true \
	)}

// Otherwise AppKit takes every press where its title bar would be.
@(private)
mac_no :: proc "c" (_: ObjC.id, _: ObjC.SEL) -> bool {return false}

// Deliver the click that activates a second window. The desktop
// dispatcher has the destination even before it becomes key.
@(private)
mac_first_mouse :: proc "c" (
	_: ObjC.id,
	_: ObjC.SEL,
	_: ^NS.Event,
) -> bool {
	return true
}

@(private)
view_method :: proc(
	cls: ObjC.Class,
	selector: cstring,
	fn: ObjC.IMP,
	encoding: cstring,
) {
	ok := ObjC.class_addMethod(
		cls,
		ObjC.sel_registerName(selector),
		fn,
		encoding,
	)
	assert(ok)
}

@(private)
view_class :: proc() -> ObjC.Class {
	if cls := ObjC.objc_lookUpClass("SkjarView"); cls != nil do return cls
	cls := ObjC.objc_allocateClassPair(
		intrinsics.objc_find_class("NSView"),
		"SkjarView",
		0,
	)
	view_method(cls, "isFlipped", auto_cast mac_yes, "B@:")
	view_method(cls, "mouseDownCanMoveWindow", auto_cast mac_no, "B@:")
	view_method(
		cls,
		"acceptsFirstMouse:",
		auto_cast mac_first_mouse,
		"B@:@",
	)
	view_method(
		cls,
		"acceptsFirstResponder",
		auto_cast mac_yes,
		"B@:",
	)
	view_method(
		cls,
		"windowShouldClose:",
		auto_cast mac_close,
		"B@:@",
	)
	view_method(
		cls,
		"viewDidChangeEffectiveAppearance",
		auto_cast mac_appearance,
		"v@:",
	)
	// A picture drawn while the window is covered may never reach the screen,
	// so draw again when any of it can be seen.
	for name in ([7]cstring{"windowDidResize:", "windowDidChangeScreen:", "windowDidChangeBackingProperties:", "windowDidMiniaturize:", "windowDidDeminiaturize:", "windowDidExpose:", "windowDidChangeOcclusionState:"}) {
		view_method(cls, name, auto_cast mac_change, "v@:@")
	}
	view_method(
		cls,
		"windowDidBecomeKey:",
		auto_cast mac_focus,
		"v@:@",
	)
	view_method(
		cls,
		"windowDidResignKey:",
		auto_cast mac_focus,
		"v@:@",
	)
	view_method(
		cls,
		"windowDidEnterFullScreen:",
		auto_cast mac_fullscreen,
		"v@:@",
	)
	view_method(
		cls,
		"windowDidExitFullScreen:",
		auto_cast mac_fullscreen,
		"v@:@",
	)
	register_input(cls)
	register_access(cls)
	ObjC.objc_registerClassPair(cls)
	return cls
}

_output_size :: proc(win: ^Window) -> (width, height: int) {
	NS.scoped_autoreleasepool()
	appkit()
	screen := NS.Screen.mainScreen()
	if win != nil && win.native.window != nil do screen = win.native.window->screen()
	if screen == nil do return
	s := screen->frame().size
	z := screen->backingScaleFactor()
	return int(s.width * z), int(s.height * z)
}

// No program here takes keys by their place yet.
_letter_key :: proc(_: ^Window, _: rune) -> (place: u8, known: bool) {
	return
}

_open_window :: proc(
	win: ^Window,
	title, app_id: cstring,
	width, height: u32,
	own_frame: bool,
) -> Window_Error {
	NS.scoped_autoreleasepool()
	app := appkit()
	if app == nil || NS.Screen.mainScreen() == nil do return .Connect_Failed
	win^ = {
		width        = width,
		height       = height,
		scale        = SCALE_UNIT,
		needs_redraw = true,
		frame        = {on = own_frame, inset = own_frame ? MAC_BUTTONS : 0},
	}
	n := &win.native
	n.ctx = context
	frame := NS.Rect {
		size = {f64(width), f64(height)},
	}
	style := NS.WindowStyleMask{.Titled, .Closable, .Resizable, .Miniaturizable}
	if own_frame do style += {.FullSizeContentView}
	n.window = NS.Window.alloc()->initWithContentRect(
		frame,
		style,
		.Buffered,
		false,
	)
	if n.window == nil do return .Surface_Failed
	if own_frame {
		n.window->setTitlebarAppearsTransparent(true)
		n.window->setTitleVisibility(.Hidden)
	}
	n.window->setReleasedWhenClosed(false)
	n.view = (^NS.View)(
		ObjC.class_createInstance(
			view_class(),
			size_of(^Window),
		),
	)
	n.view = n.view->initWithFrame(frame)
	if n.view == nil {
		n.window->close()
		n.window->release()
		return .Surface_Failed
	}
	(^^Window)(ObjC.object_getIndexedIvars(n.view))^ = win
	n.window->setContentView(n.view)
	n.window->setDelegate((^NS.WindowDelegate)(n.view))
	n.window->setAcceptsMouseMovedEvents(true)
	n.window->makeFirstResponder(n.view)
	mac_register_drop(n.view)
	name := NS.String.alloc()->initWithOdinString(string(title))
	n.window->setTitle(name)
	name->release()
	n.window->center()
	n.window->makeKeyAndOrderFront(nil)
	app->activateIgnoringOtherApps(true)
	geometry(win)
	appearance(win)
	win.focused = n.window->isKeyWindow()
	return .None
}

// When a program closes, macOS can give the front to Finder instead of the one that started it.
// Asking for the front may be refused, so put the window above the others as well. macOS also
// ignores it while a full-screen program's space is still closing, so app_events asks again.
// macOS 15 can drop every plain activate, so use the older call, as OpenJFX and SDL do.
come_forward :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	if win.native.window == nil do return
	win.native.window->makeKeyAndOrderFront(nil)
	win.native.window->orderFrontRegardless()
	NS.Application.sharedApplication()->activateIgnoringOtherApps(true)
	win.native.forward = time.tick_now()
	win.native.asked = win.native.forward
}

FRONT_AGAIN :: 100 * time.Millisecond
FRONT_LIMIT :: 2 * time.Second

@(private)
ask_again :: proc(win: ^Window) {
	n := &win.native
	if n.forward == {} do return
	if n.window == nil || bool(NS.RunningApplication.currentApplication()->isActive()) || time.tick_since(n.forward) > FRONT_LIMIT {
		n.forward = {}
	} else if time.tick_since(n.asked) >= FRONT_AGAIN {
		NS.Application.sharedApplication()->activateIgnoringOtherApps(true)
		n.asked = time.tick_now()
	}
}

_close_window :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	n := &win.native
	if n.window == nil do return
	hide_notice(win)
	release_marquee(n)
	n.window->setDelegate(nil)
	close_access(win)
	(^^Window)(ObjC.object_getIndexedIvars(n.view))^ = nil
	n.window->close()
	if n.marked != nil do n.marked->release()
	n.view->release()
	n.window->release()
	n^ = {}
}

_set_cursor :: proc(win: ^Window) {
	if win.input != nil && win.input.mouse_inside {
		apply_mac_cursor(win)
	}
}

_set_title :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	name := NS.String.alloc()->initWithOdinString(
		string(win.caption),
	)
	win.native.window->setTitle(name)
	name->release()
}

_set_visible :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	if win.hidden do win.native.window->orderOut(nil)
	else do win.native.window->makeKeyAndOrderFront(nil)
}

_set_fullscreen :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	w := win.native.window
	if win.fullscreen != (.FullScreen in w->styleMask()) do w->toggleFullScreen(nil)
}

_fix_size :: proc(win: ^Window) {
	NS.scoped_autoreleasepool()
	w := win.native.window
	w->setStyleMask(w->styleMask() - {.Resizable})
}

_open_dispatcher :: proc(d: ^Dispatcher) -> bool {
	NS.scoped_autoreleasepool()
	return appkit() != nil
}

_close_dispatcher   :: proc(d: ^Dispatcher) {}
_reserve_dispatcher :: proc(d: ^Dispatcher) {}

@(private)
post_wake :: proc(flag: ^u32) {
	if sync.atomic_exchange(flag, 1) != 0 do return
	NS.scoped_autoreleasepool()
	wake := NS.Event.otherEventWithType(
		.ApplicationDefined,
		{},
		{},
		0,
		0,
		nil,
		0,
		0,
		0,
	)
	NS.Application.sharedApplication()->postEvent(wake, false)
}

_wake_window     :: proc(w: ^Window) {post_wake(&w.native.wake)}
_wake_dispatcher :: proc(d: ^Dispatcher) {post_wake(
		&d.native.wake,
	)}

// macOS naps a program that looks idle, and can then stretch a wait of
// milliseconds to many seconds. A short wait means that something is under
// way, so hold the nap off until the next long one. Polling says nothing.
@(private)
hold_nap :: proc(timeout_ms: i32) {
	@(static) activity: ^Foundation.Object
	short := timeout_ms > 0 && timeout_ms < 1000
	if timeout_ms == 0 || short == (activity != nil) do return
	info := Foundation.ProcessInfo.processInfo()
	if !short {
		intrinsics.objc_send(nil, info, "endActivity:", activity)
		activity->release()
		activity = nil
		return
	}
	// NSActivityUserInitiatedAllowingIdleSystemSleep
	options :: u64(0xefffff)
	activity = intrinsics.objc_send(
		^Foundation.Object,
		info,
		"beginActivityWithOptions:reason:",
		options,
		Foundation.AT("Work in progress"),
	)
	if activity != nil do activity->retain()
}

@(private)
app_events :: proc(
	windows: []^Window,
	timeout_ms: i32,
) -> bool {
	NS.scoped_autoreleasepool()
	timeout_ms := timeout_ms
	for w in windows do if w.native.forward != {} && (timeout_ms < 0 || timeout_ms > 100) do timeout_ms = 100
	hold_nap(timeout_ms)
	app := NS.Application.sharedApplication()
	until := NS.Date.distantFuture()
	if timeout_ms >= 0 do until = NS.Date.dateWithTimeIntervalSinceNow(NS.TimeInterval(timeout_ms) / 1000)
	for {
		event := app->nextEventMatchingMask(
			NS.EventMaskAny,
			until,
			NS.DefaultRunLoopMode,
			true,
		)
		if event == nil do break
		until = nil
		app->sendEvent(event)
	}
	app->updateWindows()
	for w in windows {
		ask_again(w)
		if sync.atomic_exchange(&w.native.wake, 0) != 0 && w.redraw_on_wake do w.needs_redraw = true
	}
	return true
}

_poll_events :: proc(
	win: ^Window,
) -> bool {return _wait_events(win, 0)}

_wait_events :: proc(win: ^Window, timeout_ms: i32) -> bool {
	windows := [1]^Window{win}
	// A dialog or a menu can take the event that wake_window sent.
	woken := sync.atomic_load(&win.native.wake) != 0
	return app_events(windows[:], woken ? 0 : timeout_ms)
}

_dispatch :: proc(d: ^Dispatcher, timeout_ms: i32) -> bool {
	if sync.atomic_exchange(&d.native.wake, 0) != 0 do return app_events(d.windows[:], 0)
	return app_events(d.windows[:], timeout_ms)
}
