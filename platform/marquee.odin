package platform

import "core:mem"
import "core:sync"

Marquee_Target :: struct {
	id:   u32,
	w, h: int,
}

// Keep the output ratio even if the source is a low resolution cabinet
// strip. The compositor scales the resulting buffer once. No desktop
// resolution allocation or software enlargement is required.
marquee_canvas :: proc(
	t: Marquee_Target,
	w, h: int,
) -> (
	width, height: int,
) {
	width, height = w, h
	if t.w * h > t.h * w {
		width = (t.w * h + t.h / 2) / t.h
	} else {
		height = (t.h * w + t.w / 2) / t.w
	}
	return
}

MARQUEE_LIMIT :: 2048
MARQUEE_BYTES :: MARQUEE_LIMIT * MARQUEE_LIMIT * 4

marquee_bounds :: proc(t: Marquee_Target) -> (w, h: int) {
	w, h = t.w, t.h
	if dim := max(w, h); dim > MARQUEE_LIMIT {
		w, h =
			max(1, w * MARQUEE_LIMIT / dim),
			max(1, h * MARQUEE_LIMIT / dim)
	}
	return
}

@(private)
return_marquee :: proc(frame: ^Marquee_Frame) {
	if frame != nil do sync.atomic_store(&frame.reserved, 0)
}

// Called by the media worker only. Composite straight RGBA onto black
// and convert to XRGB8888 in the same pass.
queue_marquee :: proc(
	win: ^Window,
	t: Marquee_Target,
	key: u64,
	rgba: []u8,
	w, h: int,
) -> string {
	m := &win.native.marquee
	if t.w <= 0 ||
	   t.h <= 0 ||
	   w <= 0 ||
	   h <= 0 ||
	   w > MARQUEE_LIMIT ||
	   h > MARQUEE_LIMIT ||
	   len(rgba) < w * h * 4 {
		return "Invalid marquee dimensions."
	}
	cw, ch := marquee_canvas(t, w, h)
	if cw * ch > MARQUEE_BYTES / 4 do return "The marquee is too large for this display."
	for &f in m.frames {
		if _, ok := sync.atomic_compare_exchange_strong(&f.reserved, u32(0), u32(1)); !ok do continue
		if !map_marquee(&f) {
			return_marquee(&f)
			return "Could not allocate space for the marquee."
		}
		if (cw != w || ch != h) &&
		   (f.w != cw || f.h != ch || f.inner != [2]int{w, h}) {
			mem.zero(raw_data(f.pixels), cw * ch * 4)
		}
		x, y := (cw - w) / 2, (ch - h) / 2
		for row in 0 ..< h {
			dst := f.pixels[(row + y) * cw + x:][:w]
			src := rgba[row * w * 4:][:w * 4]
			for &pixel, i in dst {
				p := src[i * 4:][:4]
				a := u32(p[3])
				pixel =
					(u32(p[0]) * a / 255) << 16 |
					(u32(p[1]) * a / 255) << 8 |
					(u32(p[2]) * a / 255)
			}
		}
		f.w, f.h, f.key = cw, ch, key
		f.inner = {w, h}
		return_marquee(sync.atomic_exchange(&m.pending, &f))
		return ""
	}
	return "No marquee frame was released by the desktop."
}
