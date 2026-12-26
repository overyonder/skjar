package skjar

import "base:runtime"
import "bidi"

// Keep a single atlas for direct glyphs, Arabic forms and
// ligatures. OpenType references glyph IDs, not code points.
// The only retained table from the face is mark positioning.
@(private)
Script :: struct {
	allocator: runtime.Allocator,
	marks:     []u8,
	classes:   []u8,
	unit:      f32,
	forms:     [SCRIPT_END-SCRIPT_START][4]u16,
	index:     []u16, // Glyph ID to the baked letter, plus one
	letters:   []Letter,
	display:   []Glyph,
	large:     f32,
	ligatures: map[[2]u16]Replacement,
	chars:     [dynamic]bidi.Character,
	cells:     [dynamic]Script_Cell,
	order:     [dynamic]i32,
	stops:     [dynamic]Boundary,
}

@(private)
SCRIPT_START :: 0x0590
@(private)
SCRIPT_END :: 0x0900

@(private)
script_letter :: proc(s: ^Script, id: u16) -> Letter {
	return s.letters[s.index[id]-1]
}

@(private)
destroy_script :: proc(s: ^Script) {
	if s == nil do return
	delete(s.stops)
	delete(s.order)
	delete(s.chars)
	delete(s.cells)
	delete(s.letters, s.allocator)
	delete(s.display, s.allocator)
	delete(s.index, s.allocator)
	delete(s.ligatures)
	free(s, s.allocator)
}

@(private)
bake_script :: proc(
	atlas: ^Atlas,
	face: ^Typeface,
	bytes: []u8,
	scale: f32,
	allocator: runtime.Allocator,
	used: []bool,
	large: f32,
) -> ^Script {
	s := new(Script, allocator)
	s.allocator = allocator
	s.unit = face.outline.scale
	s.chars.allocator = allocator
	s.cells.allocator = allocator
	s.order.allocator = allocator
	s.stops.allocator = allocator
	s.marks = font_table(bytes, "GPOS", true)
	if gdef := font_table(bytes, "GDEF", true); gdef != nil {
		s.classes = offset(gdef, 4)
	}
	s.ligatures = make(map[[2]u16]Replacement, allocator)
	s.index = make([]u16, face.count, allocator)
	end := min(SCRIPT_END, len(face.index))
	for code in SCRIPT_START ..< end {
		id := face.index[code]
		if id == 0 do continue
		s.forms[code-SCRIPT_START] = [4]u16{id, id, id, id}
		s.index[id] = 1
	}
	if data := font_table(bytes, "GSUB", true); data != nil {
		substitutions(s, data, false)
		substitutions(s, data, true)
	}
	n := 0
	for &slot in s.index {
		if slot == 0 do continue
		n += 1
		slot = u16(n)
	}
	s.letters = make([]Letter, n, allocator)
	for slot, id in s.index {
		if slot == 0 do continue
		letter := bake_letter(atlas, face, u16(id), scale)
		s.letters[slot-1] = letter
	}
	// Only headings in the installed text need a larger
	// raster. Typed queries can use the smaller face.
	if large > 1 {
		s.large = large
		needed := make([]bool, face.count)
		defer delete(needed)
		for forms, i in s.forms {
			code := SCRIPT_START+i
			if used != nil && (code >= len(used) || !used[code]) do continue
			for id in forms do if id != 0 do needed[id] = true
		}
		for pair, replacement in s.ligatures {
			if needed[pair[0]] && needed[pair[1]] do needed[replacement.id] = true
		}
		for yes, id in needed {
			if !yes do continue
			if s.display == nil do s.display = make([]Glyph, n, allocator)
			s.display[s.index[id]-1] = bake_letter(atlas, face, u16(id), scale*large).glyph
		}
	}
	return s
}

// A two-byte offset measured from the start of its table.
@(private = "file")
offset :: proc(table: []u8, at: int) -> []u8 {
	n := word(table[at:])
	if n == 0 do return nil
	return table[n:]
}

// OpenType Coverage format 1 lists individual glyphs.
// Format 2 stores runs with consecutive coverage indices.
@(private = "file")
coverage :: proc(table: []u8, id: u16) -> int {
	format := word(table)
	stride := format == 1 ? 2 : 6
	lo, hi := 0, word(table[2:])
	for lo < hi {
		i := (lo+hi)/2
		entry := table[4+stride*i:]
		first := word(entry)
		last := format == 1 ? first : word(entry[2:])
		if int(id) < first {
			hi = i
		} else if int(id) > last {
			lo = i+1
		} else if format == 1 {
			return i
		} else {
			return word(entry[4:]) + int(id) - first
		}
	}
	return -1
}

@(private = "file")
substitutions :: proc(s: ^Script, data: []u8, pairs: bool) {
	features, lookups := offset(data, 6), offset(data, 8)
	for i in 0 ..< word(features) {
		rec := features[2+6*i:]
		tag := string(rec[:4])
		form := 0
		switch tag {
		case "fina": form = 1
		case "init": form = 2
		case "medi": form = 3
		case "rlig", "liga", "ccmp":
		case: continue
		}
		if (form == 0) != pairs do continue
		list := features[word(rec[4:]):]
		for j in 0 ..< word(list[2:]) {
			id := word(list[4+2*j:])
			lookup := offset(lookups, 2+2*id)
			for k in 0 ..< word(lookup[4:]) {
				t := offset(lookup, 6+2*k)
				kind := word(lookup)
				if kind == 7 {
					kind = word(t[2:])
					t = t[long_word(t[4:]):]
				}
				if kind == 1 && form != 0 {
					joining_form(s, t, form)
				} else if kind == 4 && form == 0 {
					pair_ligatures(s, t)
				} else if kind == 6 && tag == "ccmp" && word(t) == 2 {
					class_pairs(s, t, lookups)
				}
			}
		}
	}
}

@(private = "file")
joining_form :: proc(s: ^Script, t: []u8, form: int) {
	table := offset(t, 2)
	for &forms in s.forms {
		id := forms[form]
		if id == 0 do continue
		next := substitute(t, table, id)
		if next == 0 do continue
		forms[form] = next
		s.index[next] = 1
	}
}

// Base pairs such as lam-alef and mark pairs such as
// shadda-fatha use the same two-component substitution.
@(private = "file")
pair_ligatures :: proc(s: ^Script, t: []u8) {
	table := offset(t, 2)
	for slot, id in s.index {
		if slot == 0 do continue
		i := coverage(table, u16(id))
		if i < 0 do continue
		set := offset(t, 6+2*i)
		for j in 0 ..< word(set) {
			lig := offset(set, 2+2*j)
			if word(lig[2:]) != 2 do continue
			next := u16(word(lig))
			right := u16(word(lig[4:]))
			s.ligatures[{u16(id), right}] = {id = next}
			s.index[next] = 1
		}
	}
}

// GPOS mark-to-base, mark-to-ligature and mark-to-mark.
// Anchor Y increases upwards in the font and down on screen.
@(private)
mark_position :: proc(
	s: ^Script,
	mark, base: u16,
	component: int,
	stacked: bool,
) -> (at: [2]f32, ok: bool) {
	if s.marks == nil do return
	list := offset(s.marks, 8)
	for i in 0 ..< word(list) {
		lookup := offset(list, 2+2*i)
		for j in 0 ..< word(lookup[4:]) {
			t := offset(lookup, 6+2*j)
			kind := word(lookup)
			if kind == 9 {
				kind = word(t[2:])
				t = t[long_word(t[4:]):]
			}
			if kind < 4 || kind > 6 || (kind == 6) != stacked {
				continue
			}
			m := coverage(offset(t, 2), mark)
			if m < 0 do continue
			b := coverage(offset(t, 4), base)
			if b < 0 do continue
			marks, bases := offset(t, 8), offset(t, 10)
			if kind == 5 {
				bases = offset(bases, 2+2*b)
				b = min(component, word(bases)-1)
			}
			class := word(marks[2+4*m:])
			slot := b * word(t[6:]) + class
			a := offset(marks, 4+4*m)
			z := offset(bases, 2+2*slot)
			if a == nil || z == nil do continue
			dx := signed(z[2:]) - signed(a[2:])
			dy := signed(a[4:]) - signed(z[4:])
			return {f32(dx)*s.unit, f32(dy)*s.unit}, true
		}
	}
	return
}

@(private)
Replacement :: struct {
	id:   u16,
	keep: bool, // A contextual alternate leaves the second glyph intact.
}

@(private = "file")
substitute :: proc(t, table: []u8, id: u16) -> u16 {
	i := coverage(table, id)
	if i < 0 do return 0
	if word(t) == 1 do return u16(int(id) + signed(t[4:]))
	return u16(word(t[6+2*i:]))
}

@(private)
glyph_class :: proc(t: []u8, id: u16) -> int {
	if t == nil do return 0
	if word(t) == 1 {
		n := int(id) - word(t[2:])
		if n < 0 || n >= word(t[4:]) do return 0
		return word(t[6+2*n:])
	}
	lo, hi := 0, word(t[2:])
	for lo < hi {
		i := (lo+hi)/2
		entry := t[4+6*i:]
		if int(id) < word(entry) {
			hi = i
		} else if int(id) > word(entry[2:]) {
			lo = i+1
		} else {
			return word(entry[4:])
		}
	}
	return 0
}

// GSUB chaining contextual format 2 with one lookahead
// class, e.g. the wider ayin required by a following vowel.
@(private = "file")
class_pairs :: proc(s: ^Script, t, list: []u8) {
	table, input, ahead := offset(t, 2), offset(t, 6), offset(t, 8)
	for forms in s.forms {
		id := forms[0]
		if id == 0 || coverage(table, id) < 0 do continue
		group := glyph_class(input, id)
		if group >= word(t[10:]) do continue
		set := offset(t, 12+2*group)
		if set == nil do continue
		for j in 0 ..< word(set) {
			rule := offset(set, 2+2*j)
			if word(rule) != 0 || word(rule[2:]) != 1 ||
			   word(rule[4:]) != 1 || word(rule[8:]) != 1 ||
			   word(rule[10:]) != 0 {
				continue
			}
			class := word(rule[6:])
			lookup := offset(list, 2+2*word(rule[12:]))
			if word(lookup) != 1 do continue
			for k in 0 ..< word(lookup[4:]) {
				sub := offset(lookup, 6+2*k)
				next := substitute(sub, offset(sub, 2), id)
				if next == 0 do continue
				for other in s.forms {
					right := other[0]
					if right != 0 && glyph_class(ahead, right) == class {
						s.ligatures[{id, right}] = {next, true}
						s.index[next] = 1
					}
				}
			}
		}
	}
}
