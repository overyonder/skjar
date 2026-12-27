package skjar

import "base:intrinsics"
import "core:encoding/endian"
import "core:math"
import "core:mem"
import "core:unicode"
import "core:unicode/utf8"

// --- Embedded face --------------------------------------------

// DejaVu Sans Mono with Latin, Greek and Cyrillic letters and the signs that
// the widgets draw, without hinting. A program that has a monospaced face of its
// own can build with -define:SKJAR_FONT=/path/to/it.ttf, and ours stays out.
mono_bytes := #load(#config(SKJAR_FONT, "fonts/DejaVuSansMono.ttf"))

ATLAS_WIDTH :: 4096
@(private)
MAX_POINTS :: 852 // Maximum outline points per glyph

Glyph :: struct {
	u0, v0:       f32, // Top left in texels
	u1, v1:       f32, // Bottom right in texels
	off_x, off_y: f32, // Physical pixels from the baseline
	w, h:         f32, // Physical pixel extent
}

Letter :: struct {
	using glyph: Glyph,
	advance:     f32, // Logical distance to the next origin
}

Typeface :: struct {
	outline:            Face,
	index:              []u16, // Unicode scalar to glyph ID
	advances:           []u8,
	last_metric, count: int,
	ascent, descent:    f32,
}

Mono_Font :: struct {
	using typeface: Typeface,
	scale:          f32, // Raster density
	glyphs:         []Glyph,
	cell_w, cell_h: f32,
}

@(private)
Face :: struct {
	offsets: []u8, // loca
	short:   bool, // Its offsets are 16 bits wide and count pairs of bytes.
	shapes:  []u8, // glyf
	scale:   f32,  // Pixels per design unit
}

// Borrow a trusted TrueType face. Keep the bytes alive until close_typeface.
open_typeface :: proc(bytes: []u8, height: f32) -> Typeface {
	head := font_table(bytes, "head")
	metrics := font_table(bytes, "hhea")
	limits := font_table(bytes, "maxp")
	assert(word(limits[6:]) <= MAX_POINTS)

	units := height / f32(word(head[18:]))
	return {
		outline = {
			font_table(bytes, "loca"),
			signed(head[50:]) == 0,
			font_table(bytes, "glyf"),
			units,
		},
		index = unicode_index(font_table(bytes, "cmap")),
		advances = font_table(bytes, "hmtx"),
		last_metric = word(metrics[34:]) - 1,
		count = word(limits[4:]),
		ascent = f32(signed(metrics[4:])) * units,
		descent = f32(signed(metrics[6:])) * units,
	}
}

close_typeface :: proc(f: ^Typeface) {
	delete(f.index)
	f^ = {}
}

// Place just the requested glyphs of a proportional face in
// the atlas. Logical advances stay fixed across scale changes.
bake_letter :: proc(
	atlas: ^Atlas,
	f: ^Typeface,
	id: u16,
	scale: f32,
) -> Letter {
	face := f.outline
	face.scale *= scale
	advance := word(
		f.advances[4 * min(int(id), f.last_metric):],
	)
	return {
		bake_shape(atlas, face, int(id)),
		f32(advance) * f.outline.scale,
	}
}

build_mono_font :: proc() -> (font: Mono_Font) {
	font.typeface = open_typeface(mono_bytes, 16)
	font.cell_w = f32(word(font.advances)) * font.outline.scale
	font.cell_h = font.ascent - font.descent
	font.glyphs = make([]Glyph, font.count)
	return
}

destroy_mono_font :: proc(font: ^Mono_Font) {
	delete(font.glyphs)
	close_typeface(&font.typeface)
	font^ = {}
}

measure_text :: proc(font: ^Mono_Font, text: string) -> f32 {
	return f32(utf8.rune_count_in_string(text)) * font.cell_w
}

// --- TrueType tables ------------------------------------------

@(private)
word :: proc(bytes: []u8) -> int {
	return int(endian.unchecked_get_u16be(bytes[:2]))
}

@(private)
signed :: proc(bytes: []u8) -> int {
	return int(i16(word(bytes)))
}

@(private)
long_word :: proc(bytes: []u8) -> int {
	return int(endian.unchecked_get_u32be(bytes[:4]))
}

@(private)
font_table :: proc(
	face_bytes: []u8,
	name: string,
	optional := false,
) -> []u8 {
	for i in 0 ..< word(face_bytes[4:]) {
		row := face_bytes[12 + i * 16:]
		if string(row[:4]) == name {
			return(
				face_bytes[long_word(row[8:]):][:long_word(
					row[12:],
				)] \
			)
		}
	}
	if optional do return nil
	panic("Missing TrueType table")
}

@(private)
unicode_index :: proc(cmap: []u8) -> []u16 {
	WINDOWS, SYMBOLS :: 3, 0
	basic: []u8
	for i in 0 ..< word(cmap[2:]) {
		record := cmap[4 + 8 * i:]
		platform := word(record)
		if platform != 0 && (platform != WINDOWS || word(record[2:]) == SYMBOLS) do continue
		subtable := cmap[long_word(record[4:]):]
		switch word(subtable) {
		case 4:
			basic = subtable
		case 12:
			return full_index(subtable)
		}
	}
	if basic == nil do panic("Missing Unicode map")

	// Up to U+FFFF: the ends, starts, offsets and tables of its segments
	size := word(basic[6:])
	ends := basic[14:]
	starts := ends[size + 2:]
	deltas := starts[size:]
	ranges := deltas[size:]
	last := 0
	for i := 0; i < size; i += 2 {
		if word(starts[i:]) != 0xffff do last = max(last, word(ends[i:]))
	}
	ids := make([]u16, last + 1)
	for i := 0; i < size; i += 2 {
		first, delta, table := word(starts[i:]), word(deltas[i:]), word(ranges[i:])
		if first == 0xffff do continue
		for code in first ..= word(ends[i:]) {
			id := code
			if table != 0 {
				id = word(ranges[i + table + 2 * (code - first):])
				if id == 0 do continue
			}
			ids[code] = u16(id + delta)
		}
	}
	return ids
}

@(private)
full_index :: proc(subtable: []u8) -> []u16 {
	groups := subtable[16:][:12 * long_word(subtable[12:])]
	last := long_word(groups[len(groups) - 8:])
	ids := make([]u16, last + 1)
	for offset := 0; offset < len(groups); offset += 12 {
		group := groups[offset:]
		first := long_word(group)
		glyph := long_word(group[8:])
		for code in first ..= long_word(group[4:]) {
			ids[code] = u16(glyph + code - first)
		}
	}
	return ids
}

@(private)
shape :: proc(face: Face, id: int) -> []u8 {
	if face.short {
		offsets := face.offsets[2 * id:]
		return face.shapes[2 * word(offsets):2 * word(offsets[2:])]
	}
	offsets := face.offsets[4 * id:]
	return(
		face.shapes[long_word(offsets):long_word(offsets[4:])] \
	)
}

// --- Atlas packing --------------------------------------------

Atlas :: struct {
	pixels: [dynamic]u8,
	mask:   Coverage, // Reused by every outline in the sheet
	x, y:   int,      // Next free pixel
	row:    int,      // Tallest item on this line
}

bake_mono :: proc(font: ^Mono_Font, scale: f32) -> [dynamic]u8 {
	font.scale = scale
	face := font.outline
	face.scale *= scale
	atlas: Atlas
	defer delete(atlas.mask.values)
	for &glyph, id in font.glyphs do glyph = bake_shape(&atlas, face, id)
	return atlas.pixels
}

@(private)
bake_shape :: proc(
	atlas: ^Atlas,
	face: Face,
	id: int,
) -> Glyph {
	data := shape(face, id)
	if len(data) == 0 do return {}
	left := math.floor(f32(signed(data[2:])) * face.scale)
	bottom := math.floor(f32(signed(data[4:])) * face.scale)
	right := math.ceil(f32(signed(data[6:])) * face.scale)
	top := math.ceil(f32(signed(data[8:])) * face.scale)
	w, h := int(right - left), int(top - bottom)
	if w == 0 || h == 0 do return {}
	glyph, at := place_glyph(atlas, w, h, left, -top)
	mask := begin_coverage(atlas, w, h)
	trace_shape(
		mask,
		face,
		data,
		{-left, top},
		{face.scale, 0},
		{0, -face.scale},
	)
	write_coverage(mask, atlas.pixels[at:], w, h)
	return glyph
}

@(private)
begin_coverage :: proc(atlas: ^Atlas, w, h: int) -> ^Coverage {
	mask := &atlas.mask
	mask.stride, mask.height = w + 1, h
	n := mask.stride * h
	if n > len(mask.values) do resize(&mask.values, 2 * n)
	mem.zero_slice(mask.values[:n])
	return mask
}

// Closed polygons use the same rasterizer as letters.
// Reverse the winding of an interior contour to cut a hole.
bake_silhouette :: proc(
	atlas: ^Atlas,
	width, height, scale: f32,
	outlines: ..[][2]f32,
) -> Glyph {
	w := int(math.ceil(width * scale))
	h := int(math.ceil(height * scale))
	g, at := place_glyph(atlas, w, h, 0, 0)
	mask := begin_coverage(atlas, w, h)
	for loop in outlines {
		if len(loop) < 3 do continue
		last := loop[len(loop) - 1] * scale
		for point in loop {
			next := point * scale
			trace_line(mask, last, next)
			last = next
		}
	}
	write_coverage(mask, atlas.pixels[at:], w, h)
	return g
}

place_glyph :: proc(
	atlas: ^Atlas,
	w, h: int,
	left, top: f32,
) -> (
	Glyph,
	int,
) {
	assert(w <= ATLAS_WIDTH)
	if atlas.x + w > ATLAS_WIDTH {
		atlas.x = 0
		atlas.y += atlas.row + 1
		atlas.row = 0
	}
	x, y := atlas.x, atlas.y
	// Store texel coordinates so that growing a row never moves
	// earlier glyphs or invalidates their texture coordinates.
	needed := (y + h) * ATLAS_WIDTH
	if needed > len(atlas.pixels) {
		if needed > cap(atlas.pixels) {
			reserve(
				&atlas.pixels,
				max(needed, 2 * cap(atlas.pixels)),
			)
		}
		resize(&atlas.pixels, needed)
	}
	glyph := Glyph {
		f32(x),
		f32(y),
		f32(x + w),
		f32(y + h),
		left,
		top,
		f32(w),
		f32(h),
	}
	atlas.x += w + 1
	atlas.row = max(atlas.row, h)
	return glyph, y * ATLAS_WIDTH + x
}

// --- Outline decoding -----------------------------------------

@(private)
Point :: [2]f32

@(private)
trace_shape :: proc(
	mask: ^Coverage,
	face: Face,
	data: []u8,
	origin, x_axis, y_axis: Point,
) {
	if len(data) == 0 do return
	count := signed(data)
	if count > 0 {
		trace_contours(
			mask,
			x_axis,
			y_axis,
			data[10:],
			origin,
			count,
		)
		return
	}
	if count == 0 do return

	parts := data[10:]
	for {
		flags, id := word(parts), word(parts[2:])
		assert(
			flags & 2 != 0,
			"TrueType components require XY offsets",
		)
		parts = parts[4:]
		delta: Point
		if flags & 1 != 0 {
			delta = {f32(signed(parts)), f32(signed(parts[2:]))}
			parts = parts[4:]
		} else {
			delta = {f32(i8(parts[0])), f32(i8(parts[1]))}
			parts = parts[2:]
		}
		// Composite glyphs encode a uniform scale, two scales, or
		// two basis vectors as signed F2Dot14. Compose them once
		// per component, keeping ordinary outlines on the simple path.
		u, v := x_axis, y_axis
		offset := delta.x * x_axis + delta.y * y_axis
		if flags & 8 != 0 {
			k := f32(signed(parts)) / 16384
			u, v = k * x_axis, k * y_axis
			parts = parts[2:]
		} else if flags & 64 != 0 {
			u *= f32(signed(parts)) / 16384
			v *= f32(signed(parts[2:])) / 16384
			parts = parts[4:]
		} else if flags & 128 != 0 {
			u =
				(f32(signed(parts)) * x_axis +
					f32(signed(parts[2:])) * y_axis) /
				16384
			v =
				(f32(signed(parts[4:])) * x_axis +
					f32(signed(parts[6:])) * y_axis) /
				16384
			parts = parts[8:]
		}
		if flags & 0x800 != 0 do offset = delta.x * u + delta.y * v
		trace_shape(
			mask,
			face,
			shape(face, id),
			origin + offset,
			u,
			v,
		)
		if flags & 32 == 0 do break
	}
}

@(private)
trace_contours :: proc(
	mask: ^Coverage,
	x_axis, y_axis: Point,
	data: []u8,
	origin: Point,
	count: int,
) {
	ends := data[:count * 2]
	total := word(ends[len(ends) - 2:]) + 1
	rest := data[len(ends):]
	rest = rest[2 + word(rest):] // Skip hint instructions
	flags: [MAX_POINTS]u8
	points: [MAX_POINTS]Point
	for i := 0; i < total; {
		flag := rest[0]
		rest = rest[1:]
		n := 1
		if flag & 8 != 0 {
			n += int(rest[0])
			rest = rest[1:]
		}
		for j in i ..< i + n do flags[j] = flag
		i += n
	}

	// Coordinates are delta-coded across all contours, X then Y.
	aligned := x_axis.y == 0 && y_axis.x == 0
	for axis in 0 ..< 2 {
		step := axis == 0 ? x_axis.x : y_axis.y
		short := u8(2 << uint(axis))
		positive := u8(16 << uint(axis))
		position := 0
		for flag, i in flags[:total] {
			if flag & short != 0 {
				d := int(rest[0])
				rest = rest[1:]
				position += flag & positive != 0 ? d : -d
			} else if flag & positive == 0 {
				position += signed(rest)
				rest = rest[2:]
			}
			points[i][axis] =
				aligned ? origin[axis] + f32(position) * step : f32(position)
		}
	}
	if !aligned {
		for &p in points[:total] do p = origin + p.x * x_axis + p.y * y_axis
	}

	first := 0
	for i in 0 ..< count {
		end := word(ends[2 * i:]) + 1
		trace_loop(mask, points[first:end], flags[first:end])
		first = end
	}
}

// Consecutive control points imply an on-curve midpoint,
// including across the seam of a closed contour.
@(private)
trace_loop :: proc(
	mask: ^Coverage,
	points: []Point,
	flags: []u8,
) {
	last := len(points) - 1
	start := points[last]
	if flags[last] & 1 == 0 {
		start = points[0]
		if flags[0] & 1 == 0 do start = (start + points[last]) * 0.5
	}
	pen := start
	for p, i in points {
		if flags[i] & 1 != 0 {
			trace_line(mask, pen, p)
			pen = p
		} else {
			next := (i + 1) % len(points)
			end := points[next]
			if flags[next] & 1 == 0 do end = (p + end) * 0.5
			trace_curve(mask, pen, p, end)
			pen = end
		}
	}
	trace_line(mask, pen, start)
}

// --- Signed scanline coverage ---------------------------------

@(private)
SAMPLES  :: 8
Coverage :: struct {
	values:         [dynamic]f32,
	stride, height: int,
}

@(private)
trace_curve :: proc(mask: ^Coverage, a, b, c: Point) {
	bend := a - 2 * b + c
	if max(abs(bend.x), abs(bend.y)) < 0.25 {
		trace_line(mask, a, c)
		return
	}
	left, right := (a + b) * 0.5, (b + c) * 0.5
	middle := (left + right) * 0.5
	trace_curve(mask, a, left, middle)
	trace_curve(mask, middle, right, c)
}

// Each crossing changes the winding of all pixels to its right.
// Split the change between adjacent columns for fractional X.
@(private)
trace_line :: proc(mask: ^Coverage, a, b: Point) {
	if a.y == b.y do return
	slope := (b.x - a.x) / (b.y - a.y)
	direction := f32(1) if b.y > a.y else f32(-1)
	first := int(math.ceil(min(a.y, b.y) * SAMPLES - 0.5))
	end := int(math.ceil(max(a.y, b.y) * SAMPLES - 0.5))
	width := mask.stride - 1
	for i in max(first, 0) ..< min(end, SAMPLES * mask.height) {
		y := (f32(i) + 0.5) / SAMPLES
		x := clamp(a.x + (y - a.y) * slope, 0, f32(width))
		col := int(x)
		if col == width do continue
		fraction := x - f32(col)
		at := (i / SAMPLES) * mask.stride + col
		mask.values[at] += direction * (1 - fraction)
		mask.values[at + 1] += direction * fraction
	}
}

@(private)
write_coverage :: proc(
	mask: ^Coverage,
	pixels: []u8,
	w, h: int,
) {
	for y in 0 ..< h {
		winding: f32
		for x in 0 ..< w {
			winding += mask.values[y * mask.stride + x]
			pixels[y * ATLAS_WIDTH + x] = u8(
				min(abs(winding) * (255.0 / SAMPLES), 255),
			)
		}
	}
}

// A Unifont packed for the program: the block of each 256 code points,
// the blocks, then their glyphs in code point order. A glyph is 16 rows
// of one or two bytes, and one bit is a pixel.
@(private)
Fallback_Pages :: [0x1100]u16le // One more than the block, or 0

@(private)
Fallback_Block :: struct #packed {
	first:   u32le, // Its first glyph, in units of 16 bytes
	present: [4]u64le,
	wide:    [4]u64le, // These glyphs take two units
}

// Add missing glyphs from a packed Unifont. The caller selects the
// code points needed in this atlas, and only their pixels are read.
bake_fallback :: proc(
	font: ^Font,
	atlas: ^Atlas,
	data: []u8,
	used: []u64,
	scale: f32,
) {
	pages := (^Fallback_Pages)(raw_data(data))
	count: u16le
	for page in pages do count = max(count, page)
	rest := data[size_of(Fallback_Pages):]
	blocks := ([^]Fallback_Block)(raw_data(rest))[:count]
	glyphs := rest[int(count) * size_of(Fallback_Block):]
	// Latin has its own table. Don't visit empty pages or
	// unpack the character set into individual bytes.
	words := min(len(used), len(pages)*4)
	wanted := 0
	for i in 4 ..< words {
		page := pages[i>>2]
		if used[i] == 0 || page == 0 do continue
		found := used[i] & u64(blocks[page-1].present[i&3])
		wanted += int(intrinsics.count_ones(found))
	}
	reserve(&font.extended, len(font.extended)+wanted)
	for i in 4 ..< words {
		if used[i] == 0 do continue
		page := pages[i>>2]
		if page == 0 do continue
		block := &blocks[page-1]
		slot := i&3
		present := u64(block.present[slot])
		wide := u64(block.wide[slot])
		mask := present & used[i]
		if mask == 0 do continue
		// Each earlier character takes one unit plus another
		// for a wide glyph. Count both from the packed masks.
		first := int(block.first)
		for j in 0 ..< slot {
			first += int(intrinsics.count_ones(u64(block.present[j])))
			first += int(intrinsics.count_ones(u64(block.wide[j])))
		}
		for ; mask != 0; mask &= mask-1 {
			bit := intrinsics.count_trailing_zeros(mask)
			code := rune(i<<6 | int(bit))
			if code in font.extended do continue
			prior := (u64(1)<<bit)-1
			at := first + int(intrinsics.count_ones(present & prior)) +
			      int(intrinsics.count_ones(wide & prior))
			units := 1 + int(wide>>bit & 1)
			font.extended[code] = bake_bitmap(
				atlas,
				glyphs[16*at:][:16*units],
				unicode.is_nonspacing_mark(code),
				scale,
			)
		}
	}
}

@(private)
bake_bitmap :: proc(
	atlas: ^Atlas,
	pixels: []u8,
	mark: bool,
	scale: f32,
) -> Letter {
	w := len(pixels) / 2
	offset := mark ? f32(w) : 0
	glyph, at := place_glyph(atlas, w, 16, -offset, -13)
	for value, i in pixels {
		y := 8 * i / w
		x := 8 * i % w
		for j in 0 ..< 8 {
			if value & (u8(128) >> uint(j)) != 0 {
				atlas.pixels[at + y * ATLAS_WIDTH + x + j] = 255
			}
		}
	}
	// Unifont is a fixed bitmap. Preserve its logical size.
	glyph.w = math.round(glyph.w * scale)
	glyph.h = math.round(glyph.h * scale)
	glyph.off_x *= scale
	glyph.off_y *= scale
	return {glyph, f32(w) - offset}
}
