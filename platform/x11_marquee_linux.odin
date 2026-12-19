#+build linux
#+private
package platform

import "core:sync"
import x "vendor:x11/xlib"
import xr "vendor:x11/xrender"

// An override-redirect window occupies only the selected monitor.
// Its input shape is empty so clicks and focus stay with the active window.
foreign import shape "system:Xext"
foreign shape {
	XShapeQueryVersion      :: proc(d: ^x.Display, major, minor: ^i32) -> b32 ---
	XShapeCombineRectangles :: proc(d: ^x.Display, window: x.Window, kind, dx, dy: i32, rects: [^]x.XRectangle, count, op, order: i32) ---
}

X11_Marquee :: struct {
	window:     x.Window,
	target:     Marquee_Target,
	key:        u64,
	background: x.Pixmap,
	pixels:     x.Pixmap,
	src, dst:   xr.Picture,
	image:      ^x.XImage,
}

x11_marquee_supported :: proc(d: ^x.Display) -> bool {
	screen := x.DefaultScreen(d)
	visual := x.DefaultVisual(d, screen)
	if x.DefaultDepth(d, screen) != 24 ||
	   visual.red_mask != 0xff0000 ||
	   visual.green_mask != 0xff00 ||
	   visual.blue_mask != 0xff {
		return false
	}
	major, minor: i32
	if !XShapeQueryVersion(d, &major, &minor) || (major == 1 && minor < 1) do return false
	if !xr.RenderQueryVersion(d, &major, &minor) || (major == 0 && minor < 6) do return false
	return xr.RenderFindVisualFormat(d, visual) != nil
}

close_x11_marquee :: proc(n: ^Native_Window) {
	d, m := n.x11.display, &n.x11.marquee
	if m.window != 0 do x.DestroyWindow(d, m.window)
	if m.src != 0 do xr.RenderFreePicture(d, m.src)
	if m.dst != 0 do xr.RenderFreePicture(d, m.dst)
	if m.pixels != 0 do x.FreePixmap(d, m.pixels)
	if m.background != 0 do x.FreePixmap(d, m.background)
	if m.image != nil do x.DestroyImage(m.image)
	m^ = {}
}

x11_target_output :: proc(
	win: ^Window,
	target: Marquee_Target,
) -> ^Scale_Output {
	for &o in win.native.scaling.outputs {
		if o.id == target.id &&
		   !o.inside &&
		   int(o.width) == target.w &&
		   int(o.height) == target.h {
			return &o
		}
	}
	return nil
}

// Keep a still image when an unrelated screen changes. An unplug or
// moving the main window onto the marquee monitor must immediately hide it.
position_x11_marquee :: proc(win: ^Window) {
	n := &win.native.x11
	m := &n.marquee
	if m.window == 0 do return
	if o := x11_target_output(win, m.target); o != nil {
		x.MoveWindow(n.display, m.window, o.x, o.y)
	} else {
		hide_marquee(win)
	}
}

// Keep the scaled picture on the X server as the window background.
// Expose events then need neither a fresh decode nor another upload.
open_x11_marquee :: proc(
	win: ^Window,
	t: Marquee_Target,
	key: u64,
	f: ^Marquee_Frame,
) -> (
	ok: bool,
) {
	n := &win.native.x11
	d, m := n.display, &n.marquee
	o := x11_target_output(win, t)
	if o == nil || !n.can_show_marquee do return false
	defer if !ok do close_x11_marquee(&win.native)
	w, h := u32(t.w), u32(t.h)
	visual := x.DefaultVisual(d, x.DefaultScreen(d))
	format := xr.RenderFindVisualFormat(d, visual)
	m.target, m.key = t, key
	m.image = x.CreateImage(
		d,
		visual,
		24,
		.ZPixmap,
		0,
		nil,
		u32(f.w),
		u32(f.h),
		32,
		i32(f.w * 4),
	)
	if m.image == nil || m.image.bits_per_pixel != 32 do return false
	m.pixels = x.CreatePixmap(d, n.root, u32(f.w), u32(f.h), 24)
	m.background = x.CreatePixmap(d, n.root, w, h, 24)
	m.src = xr.RenderCreatePicture(d, m.pixels, format, {}, nil)
	m.dst = xr.RenderCreatePicture(
		d,
		m.background,
		format,
		{},
		nil,
	)
	transform: xr.XTransform
	transform.raw_matrix[0][0] = xr.XDoubleToFixed(
		f64(f.w) / f64(w),
	)
	transform.raw_matrix[1][1] = xr.XDoubleToFixed(
		f64(f.h) / f64(h),
	)
	transform.raw_matrix[2][2] = 1 << 16
	xr.RenderSetPictureTransform(d, m.src, &transform)
	xr.RenderSetPictureFilter(d, m.src, "bilinear", nil, 0)
	attr := x.XSetWindowAttributes {
		override_redirect = true,
		background_pixmap = m.background,
	}
	m.window = x.CreateWindow(
		d,
		n.root,
		o.x,
		o.y,
		w,
		h,
		0,
		24,
		.InputOutput,
		visual,
		{.CWOverrideRedirect, .CWBackPixmap},
		&attr,
	)
	if m.window == 0 do return false
	x.StoreName(d, m.window, "Marquee")
	hints := x.XWMHints {
		flags = {.InputHint},
		input = false,
	}
	x.SetWMHints(d, m.window, &hints)
	SHAPE_INPUT :: 2
	XShapeCombineRectangles(
		d,
		m.window,
		SHAPE_INPUT,
		0,
		0,
		nil,
		0,
		0,
		0,
	)
	return true
}

present_x11_marquee :: proc(
	win: ^Window,
	t: Marquee_Target,
	key: u64,
) -> bool {
	n := &win.native
	d, m := n.x11.display, &n.x11.marquee
	if m.target != t || m.key != key do close_x11_marquee(n)
	f := sync.atomic_exchange(&n.marquee.pending, nil)
	if f == nil do return true
	defer return_marquee(f)
	if t.id == 0 || key == 0 || f.key != key do return true
	if m.image != nil &&
	   (int(m.image.width) != f.w ||
			   int(m.image.height) != f.h) {
		close_x11_marquee(n)
	}
	first := m.window == 0
	if first && !open_x11_marquee(win, t, key, f) do return false
	// XPutImage consumes the worker's bytes synchronously. The XImage
	// never owns the frame's mapping.
	m.image.data = raw_data(f.pixels)
	x.PutImage(
		d,
		m.pixels,
		x.DefaultGC(d, x.DefaultScreen(d)),
		m.image,
		0,
		0,
		0,
		0,
		u32(f.w),
		u32(f.h),
	)
	m.image.data = nil
	xr.RenderComposite(
		d,
		.Src,
		m.src,
		0,
		m.dst,
		0,
		0,
		0,
		0,
		0,
		0,
		u32(t.w),
		u32(t.h),
	)
	if first {
		x.MapRaised(d, m.window)
	} else {
		x.ClearWindow(d, m.window)
	}
	x.Flush(d)
	return true
}
