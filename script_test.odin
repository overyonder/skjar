#+test
package skjar

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:time"
import "headless"
import "core:os"
import "core:strings"
import "core:testing"

// hb-shape --show-text --no-glyph-names -O json font.ttf < runs > shapes
// odin test . -define:SKJAR_SCRIPT_FONT=font.ttf -define:SKJAR_SHAPES=shapes
// Each input line is a single Arabic or Hebrew run in logical order.
SCRIPT_FONT :: #config(SKJAR_SCRIPT_FONT, "")
SHAPES :: #config(SKJAR_SHAPES, "")

@(private)
match_glyphs :: proc(t: ^testing.T) {
	font, err := os.read_entire_file(SCRIPT_FONT, context.allocator)
	assert(err == nil)
	defer delete(font)
	data, err2 := os.read_entire_file(SHAPES, context.allocator)
	assert(err2 == nil)
	defer delete(data)
	atlas: Atlas
	defer delete(atlas.mask.values)
	defer delete(atlas.pixels)
	face: Font
	bake_font(&face, &atlas, font, 16, 1, script_allocator = context.allocator)
	defer destroy_font(&face)
	tt := open_typeface(font, 16)
	defer close_typeface(&tt)
	s := face.script
	Expected :: struct {g, cl, dx, dy, ax, ay: int}
	cases, failures := 0, 0
	text := string(data)
	for row in strings.split_lines_iterator(&text) {
		if row == "" do continue
		cases += 1
		value := row[1:len(row)-1]
		result, ok := strings.split_lines_iterator(&text)
		assert(ok)
		glyphs: []Expected
		assert(json.unmarshal(transmute([]u8)result, &glyphs) == nil)
		x := 0
		for &g in glyphs {
			g.dx += x
			x += g.ax
		}
		line := shape_line(s, &face, value)
		failed := int(line.width/s.unit) != x
		count := 0
		for index in line.order {
			c := s.cells[index]
			if .Skip in c.flags do continue
			id := c.id
			if id == 0 do id = tt.index[s.chars[index].code]
			matched := false
			for &g in glyphs {
				if g.g == int(id) && g.dx == int(c.x/s.unit) &&
				   g.dy == -int(c.y/s.unit) && g.ax == int(c.width/s.unit) {
					g.g = -1
					matched = true
					break
				}
			}
			if !matched {
				if !failed && failures < 16 {
					fmt.println(value, s.chars[index].code, "got", id, int(c.x/s.unit), -int(c.y/s.unit), int(c.width/s.unit), "wanted", glyphs)
				}
				failed = true
			}
			count += 1
		}
		if failed || count != len(glyphs) {
			if failures < 16 && int(line.width/s.unit) != x {
				fmt.println(value, "width", int(line.width/s.unit), "wanted", x)
			}
			failures += 1
		}
		delete(glyphs)
	}
	testing.expect(t, cases > 0)
	testing.expect_value(t, failures, 0)
	fmt.println(cases, "runs,", failures, "failed")
}

when SCRIPT_FONT != "" && SHAPES != "" {
	@(test)
	compare_shaper :: proc(t: ^testing.T) {
		match_glyphs(t)
	}
}

// Repeated clicks must reproduce the same insertion offset and
// geometry, including the first click after changing the viewport.
@(private)
replay_editor :: proc(t: ^testing.T) {
	font, err := os.read_entire_file(SCRIPT_FONT, context.allocator)
	assert(err == nil)
	defer delete(font)
	allocations: mem.Tracking_Allocator
	mem.tracking_allocator_init(&allocations, context.allocator)
	defer mem.tracking_allocator_destroy(&allocations)
	context.allocator = mem.tracking_allocator(&allocations)
	atlas: Atlas
	defer delete(atlas.mask.values)
	defer delete(atlas.pixels)
	face: Font
	bake_font(&face, &atlas, font, 16, 1, script_allocator = context.allocator)
	defer destroy_font(&face)
	ctx: Context
	init_context(&ctx, nil)
	defer destroy_context(&ctx)
	text := "שלום\nשלום עולם שלום עולם שלום עולם שלום עולם שלום עולם שלום עולם"
	buf := transmute([]u8)text
	size := len(text)
	area: Text_Area
	defer destroy_text_area(&area)
	now := time.tick_now()
	first := strings.index_byte(text, '\n')+1
	for width in ([3]f32{160, 96, 120}) {
		for y in ([4]f32{14, 34, 34, 14}) {
			if y == 34 {
				headless.set_caret(&area.caret, first+(size-first)/4/2*2)
				input: headless.Input
				frame(&ctx, {300, 160}, &input, now)
				text_area(&ctx, {0,0,width,64}, buf, &size, &area, &face)
				testing.expect(t, area.caret.pan > 0)
			}
			x := width-24
			at, pan := 0, f32(0)
			count: i64
			for pass in 0..<3 {
				input := headless.Input{
					mouse_pressed = true, mouse_inside = true,
					press_x = x, press_y = y, mouse_x = x, mouse_y = y,
				}
				frame(&ctx, {300,160}, &input, now)
				text_area(&ctx, {0,0,width,64}, buf, &size, &area, &face)
				if pass == 0 {
					at, pan = area.caret.at, area.caret.pan
					testing.expect(t, y == 14 ? at > 0 && at < first-1 : at > first && at < size)
					count = allocations.total_allocation_count
				} else {
					testing.expect_value(t, area.caret.at, at)
					testing.expect_value(t, area.caret.pan, pan)
					testing.expect_value(t, allocations.total_allocation_count, count)
				}
			}
		}
	}
}

when SCRIPT_FONT != "" {
	@(test)
	replay_script_editor :: proc(t: ^testing.T) {
		replay_editor(t)
	}
}
