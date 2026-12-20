package platform

import "base:runtime"
import "core:strings"
import "core:sync"
import CG "core:sys/darwin/CoreGraphics"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"

Marquee_Output :: struct {
	frames:  [3]Marquee_Frame,
	pending: ^Marquee_Frame,
	window:  ^NS.Window,
	target:  Marquee_Target,
	key:     u64,
}

marquee_count :: proc(win: ^Window) -> int {
	if win == nil do return 0
	NS.scoped_autoreleasepool()
	return int(NS.Screen.screens()->count())
}

@(private)
screen_at :: proc(i: int) -> ^NS.Screen {
	screens := NS.Screen.screens()
	if i < 0 || i >= int(screens->count()) do return nil
	return (^NS.Screen)(screens->objectAtIndex(NS.UInteger(i)))
}

marquee_connector :: proc(
	win: ^Window,
	i: int,
) -> (
	name: string,
	inside: bool,
) {
	NS.scoped_autoreleasepool()
	screen := screen_at(i)
	if screen == nil || win == nil do return
	return strings.clone(
			screen->localizedName()->odinString(),
			context.temp_allocator,
		),
		screen == win.native.window->screen()
}

marquee_target :: proc(
	win: ^Window,
	name: string,
) -> (
	t: Marquee_Target,
	issue: string,
) {
	if name == "" || win == nil do return
	NS.scoped_autoreleasepool()
	inside := false
	for i in 0 ..< marquee_count(win) {
		screen := screen_at(i)
		if screen == nil || screen->localizedName()->odinString() != name do continue
		if screen == win.native.window->screen() {
			inside = true
			continue
		}
		z := screen->backingScaleFactor()
		size := screen->frame().size
		return {
				u32(i + 1),
				int(size.width * z),
				int(size.height * z),
			},
			""
	}
	if inside do return {}, "Move the main window off this display to show the marquee."
	return {}, "Waiting for this display to reconnect."
}

// Core Animation may keep an image after its window has gone away. Hand
// the provider the pixels themselves, never a pointer back to the window.
@(private)
release_pixels :: proc "c" (
	_: rawptr,
	pixels: rawptr,
	_: uint,
) {
	context = runtime.default_context()
	free(pixels, runtime.heap_allocator())
}

present_marquee :: proc(
	win: ^Window,
	target: Marquee_Target,
	key: u64,
) -> bool {
	NS.scoped_autoreleasepool()
	m := &win.native.marquee
	screen := screen_at(int(target.id) - 1)
	if screen == nil ||
	   screen == win.native.window->screen() ||
	   key == 0 {
		hide_marquee(win)
		return true
	}
	f := sync.atomic_exchange(&m.pending, nil)
	if f != nil && f.key != key {
		return_marquee(f)
		f = nil
	}
	if target != m.target || m.key != key do hide_marquee(win)
	if f == nil do return true
	defer return_marquee(f)
	provider := CG.DataProviderCreateWithData(
		nil,
		raw_data(f.pixels),
		uint(4 * f.w * f.h),
		release_pixels,
	)
	if provider == nil do return false
	f.pixels, f.inner = nil, {}
	defer CG.DataProviderRelease(provider)
	space := CG.ColorSpaceCreateDeviceRGB()
	defer CG.ColorSpaceRelease(space)
	info := CG.BitmapInfo(
		u32(CG.BitmapInfo.ByteOrder32Little) |
		u32(CG.ImageAlphaInfo.NoneSkipFirst),
	)
	image := CG.ImageCreate(
		uint(f.w),
		uint(f.h),
		8,
		32,
		uint(4 * f.w),
		space,
		info,
		provider,
		nil,
		true,
		.Default,
	)
	if image == nil do return false
	defer CG.ImageRelease(image)
	if m.window == nil {
		m.window = NS.Window.alloc()->initWithContentRect(
			screen->frame(),
			{},
			.Buffered,
			false,
		)
		if m.window == nil do return false
		m.window->setReleasedWhenClosed(false)
		m.window->setIgnoresMouseEvents(true)
		m.window->setBackgroundColor(NS.Color.blackColor())
		m.window->setLevel(NS.WindowLevel(3))
		m.window->contentView()->setWantsLayer(true)
	}
	m.target, m.key = target, key
	CA.Transaction.begin()
	CA.Transaction.setDisableActions(true)
	m.window->contentView()->layer()->setContents(
		ObjC.id(image),
	)
	CA.Transaction.commit()
	m.window->orderFrontRegardless()
	return true
}

hide_marquee :: proc(win: ^Window) {
	if win == nil do return
	NS.scoped_autoreleasepool()
	m := &win.native.marquee
	if m.window != nil {
		m.window->close()
		m.window->release()
	}
	m.window, m.target, m.key = nil, {}, 0
	return_marquee(sync.atomic_exchange(&m.pending, nil))
}

stop_marquee :: proc(win: ^Window) {
	hide_marquee(win)
}

@(private)
release_marquee :: proc(n: ^Native_Window) {
	if n.marquee.window != nil {
		n.marquee.window->close()
		n.marquee.window->release()
	}
	for &frame in n.marquee.frames do delete(frame.pixels, runtime.heap_allocator())
}
