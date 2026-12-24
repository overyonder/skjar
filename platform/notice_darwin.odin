package platform

import "base:runtime"
import "core:mem"
import CG "core:sys/darwin/CoreGraphics"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "vendor:darwin/AppKit"

Notice :: struct {
	window: ^NS.Window,
}

// A clear window over every space, fullscreen ones too. It ignores the pointer
// and never becomes the key window, so the program underneath keeps both.
show_notice :: proc(win: ^Window, pixels: []u32, w, h: int, scale: f32) -> bool {
	NS.scoped_autoreleasepool()
	hide_notice(win)
	own, err := mem.make([]u32, len(pixels), runtime.heap_allocator())
	if err != nil do return false
	copy(own, pixels)
	provider := CG.DataProviderCreateWithData(nil, raw_data(own), uint(len(own)*4), release_pixels)
	if provider == nil {
		delete(own, runtime.heap_allocator())
		return false
	}
	defer CG.DataProviderRelease(provider)
	space := CG.ColorSpaceCreateDeviceRGB()
	defer CG.ColorSpaceRelease(space)
	info := CG.BitmapInfo(u32(CG.BitmapInfo.ByteOrder32Little) | u32(CG.ImageAlphaInfo.PremultipliedFirst))
	image := CG.ImageCreate(uint(w), uint(h), 8, 32, uint(4*w), space, info, provider, nil, true, .Default)
	if image == nil do return false
	defer CG.ImageRelease(image)
	screen := NS.Screen.mainScreen() // The one with the keyboard's focus
	if screen == nil do return false
	frame := screen->frame()
	width, height := f64(f32(w)/scale), f64(f32(h)/scale)
	place := frame
	place.origin.x += type_of(place.origin.x)((f64(frame.size.width) - width) / 2)
	place.origin.y += NOTICE_MARGIN
	place.size.width, place.size.height = type_of(place.size.width)(width), type_of(place.size.height)(height)
	c := &win.native.notice
	c.window = NS.Window.alloc()->initWithContentRect(place, {}, .Buffered, false)
	if c.window == nil do return false
	c.window->setReleasedWhenClosed(false)
	c.window->setIgnoresMouseEvents(true)
	c.window->setOpaque(false)
	c.window->setHasShadow(false)
	c.window->setBackgroundColor(NS.Color.clearColor())
	c.window->setLevel(NS.WindowLevel(1000)) // Above the screen saver's
	c.window->setCollectionBehavior({.CanJoinAllSpaces, .FullScreenAuxiliary, .Stationary})
	c.window->contentView()->setWantsLayer(true)
	c.window->contentView()->layer()->setContents(ObjC.id(image))
	c.window->orderFrontRegardless()
	return true
}

hide_notice :: proc(win: ^Window) {
	if win == nil do return
	NS.scoped_autoreleasepool()
	c := &win.native.notice
	if c.window != nil {
		c.window->close()
		c.window->release()
	}
	c.window = nil
}
