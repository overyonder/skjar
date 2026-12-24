package keys

import "core:strconv"
import "core:strings"
import "core:unicode"

// The first eight are real, and what the desktop reports. A layout gives the
// others names, such as LevelThree, and says which real ones they stand for.
Modifiers :: distinct bit_set[0 ..< 32; u32]
SHIFT     :: Modifiers{0}
LOCK      :: Modifiers{1}
CONTROL   :: Modifiers{2}
ALT       :: Modifiers{3}
COMMAND   :: Modifiers{6}

Keymap :: struct {
	keys:    []Key, // By the desktop's code
	groups:  [dynamic]Group,
	symbols: [dynamic]Symbol,
	texts:   [dynamic]Symbol, // Where one press gives several, their count goes first
	kinds:   [dynamic]Kind,
	levels:  [dynamic]Level,
	count:   int, // The most groups that a key has
	virtual: [32]Modifiers,
}

// A group is one language of the layout.
Key    :: struct {
	first:       u16,
	count:       u8,
	beyond:      enum u8 {
		Wrap,
		Clamp,
		Redirect,
	},
	redirect:    u8,
}
Group  :: struct {
	kind, count: u8,
	first:       u32,
}
// How modifiers choose one of the symbols on a key
Kind   :: struct {
	mods:         Modifiers,
	first, count: u16,
}
Level  :: struct {
	mods, keeps: Modifiers,
	index:       u8,
}

@(private = "file")
SEVERAL :: Symbol(0x8000_0000)

delete_keymap :: proc(k: ^Keymap) {
	delete(k.keys)
	delete(k.groups)
	delete(k.symbols)
	delete(k.texts)
	delete(k.kinds)
	delete(k.levels)
	k^ = {}
}

@(private = "file")
in_range :: proc(k: Key, group: int) -> int {
	if group >= 0 && group < int(k.count) do return group
	switch k.beyond {
	case .Clamp:
		return group < 0 ? 0 : int(k.count) - 1
	case .Redirect:
		return k.redirect < k.count ? int(k.redirect) : 0
	case .Wrap:
	}
	return group %% int(k.count)
}

@(private = "file")
find_level :: proc(k: ^Keymap, kind: Kind, mods: Modifiers) -> Level {
	for l in k.levels[kind.first:][:kind.count] do if l.mods == mods & kind.mods do return l
	return {}
}

// A character that may have a capital. Written as UNICODE, the first 256 are
// letters of another alphabet, for a font that has them there.
@(private = "file")
letter :: proc(s: Symbol) -> rune {
	return s >= UNICODE && s < UNICODE + 0x100 ? 0 : character(s)
}

// What a key gives. `several` holds them all when there's more than one.
key_symbol :: proc(k: ^Keymap, code: u32, mods: Modifiers, group: int) -> (s: Symbol, several: []Symbol) {
	if int(code) >= len(k.keys) || k.keys[code].count == 0 do return
	key := k.keys[code]
	g := k.groups[int(key.first) + in_range(key, group %% k.count)]
	kind := k.kinds[g.kind]
	mods := mods
	for m in mods do if m >= 8 do mods += k.virtual[m]
	level := find_level(k, kind, mods)
	if level.index >= g.count do return
	s = k.symbols[int(g.first) + int(level.index)]
	if s & SEVERAL != 0 {
		at := int(s - SEVERAL)
		return NOTHING, k.texts[at + 1:][:k.texts[at]]
	}
	// Caps Lock still counts where the layout has no use of its own for it.
	if mods & LOCK != {} && kind.mods & LOCK - level.keeps == {} {
		ch := letter(s)
		up := ch == 'ß' ? 'ẞ' : unicode.to_upper(ch)
		if up != ch do s = character_symbol(up)
	}
	return
}

// --- The layout's text ------------------------------------------

@(private = "file")
Token :: enum u8 {
	End,
	Word,
	Text,
	Key,
	Sign,
}

@(private = "file")
Reader :: struct {
	using keymap: ^Keymap,
	text:         string,
	at:           int,
	token:        Token,
	word:         string,
	sign:         u8,
	bad:          bool,
	codes:        map[string]u16,
	names:        [32]string, // Of the modifiers
	kind_names:   [dynamic]string,
	meanings:     [dynamic]Meaning,
	held:         []Modifiers, // Which modifiers each key works
	acts:         []u32, // The groups whose keys say themselves what they do
	named:        [dynamic]Named,
}

// A key that says itself which of the named modifiers it works
@(private = "file")
Named :: struct {
	code: int,
	mods: Modifiers,
}

// What a key with this symbol does for the modifiers that it works
@(private = "file")
Meaning :: struct {
	symbol:     Symbol,
	mods:       Modifiers,
	match:      enum u8 {
		Exactly,
		All,
		None,
		Any,
		Any_Or_None,
	},
	first_only: bool,
	virtual:    i8,
}

@(private = "file")
advance :: proc(r: ^Reader) {
	for r.at < len(r.text) {
		c := r.text[r.at]
		if c <= ' ' {
			r.at += 1
		} else if c == '#' || c == '/' && strings.has_prefix(r.text[r.at:], "//") {
			end := strings.index_byte(r.text[r.at:], '\n')
			r.at = end < 0 ? len(r.text) : r.at + end
		} else do break
	}
	r.word, r.sign = "", 0
	if r.at >= len(r.text) {
		r.token = .End
		return
	}
	start := r.at
	c := r.text[r.at]
	r.at += 1
	switch c {
	case '"', '<':
		close := u8('"') if c == '"' else '>'
		end := strings.index_byte(r.text[r.at:], close)
		if end < 0 {
			r.token, r.bad, r.at = .End, true, len(r.text)
			return
		}
		r.token = c == '"' ? .Text : .Key
		r.word = r.text[r.at:][:end]
		r.at += end + 1
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
		for r.at < len(r.text) {
			switch r.text[r.at] {
			case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
				r.at += 1
				continue
			}
			break
		}
		r.token, r.word = .Word, r.text[start:r.at]
	case:
		r.token, r.sign = .Sign, c
	}
}

@(private = "file")
taken :: proc(r: ^Reader, sign: u8) -> bool {
	if r.token != .Sign || r.sign != sign do return false
	advance(r)
	return true
}

@(private = "file")
expect :: proc(r: ^Reader, sign: u8) {
	if !taken(r, sign) do r.bad = true
}

@(private = "file")
take_word :: proc(r: ^Reader) -> (word: string) {
	if r.token == .End || r.token == .Sign do r.bad = true
	word = r.word
	advance(r)
	return
}

// To the end of a statement, over anything in brackets
@(private = "file")
skip_until :: proc(r: ^Reader, ends: string) {
	depth := 0
	for r.token != .End && !r.bad {
		if r.token == .Sign {
			if depth == 0 && strings.index_byte(ends, r.sign) >= 0 do return
			switch r.sign {
			case '{', '[', '(': depth += 1
			case '}', ']', ')': depth -= 1
			}
			if depth < 0 do r.bad = true
		}
		advance(r)
	}
	r.bad = true
}

@(private = "file")
number :: proc(word: string) -> (value: int, ok: bool) {
	return strconv.parse_int(word)
}

@(private = "file")
modifier :: proc(r: ^Reader, name: string) -> int {
	for known, i in r.names do if known != "" && strings.equal_fold(known, name) do return i
	return -1
}

@(private = "file")
take_modifiers :: proc(r: ^Reader) -> (mods: Modifiers) {
	for !r.bad {
		word := take_word(r)
		if value, ok := number(word); ok do mods += transmute(Modifiers)u32(value)
		else if strings.equal_fold(word, "all") do mods = Modifiers{0, 1, 2, 3, 4, 5, 6, 7}
		else if i := modifier(r, word); i >= 0 do mods += {i}
		if !taken(r, '+') do break
	}
	return
}

// Names count on from the real ones, in the order that they first appear.
@(private = "file")
take_virtual :: proc(r: ^Reader) {
	for !r.bad {
		name := take_word(r)
		at := modifier(r, name)
		if at < 0 {
			at = 8
			for at < len(r.names) && r.names[at] != "" do at += 1
			if at == len(r.names) {
				r.bad = true
				return
			}
			r.names[at] = name
		}
		if taken(r, '=') do r.virtual[at] = take_modifiers(r)
		if !taken(r, ',') do break
	}
}

// "2", "Level2" or "Group2" between brackets, from 0
@(private = "file")
take_index :: proc(r: ^Reader) -> int {
	word := take_word(r)
	for len(word) > 0 && (word[0] < '0' || word[0] > '9') do word = word[1:]
	value, ok := number(word)
	if !ok || value < 1 || value > 255 {
		r.bad = true
		return 0
	}
	return value - 1
}

// Read a keymap in the first XKB text format, which is what Wayland sends.
read_keymap :: proc(k: ^Keymap, text: string) -> bool {
	r := Reader{keymap = k, text = text}
	r.names = {0 = "Shift", 1 = "Lock", 2 = "Control", 3 = "Mod1", 4 = "Mod2", 5 = "Mod3", 6 = "Mod4", 7 = "Mod5"}
	r.codes.allocator = context.temp_allocator
	r.kind_names.allocator = context.temp_allocator
	r.meanings.allocator = context.temp_allocator
	r.named.allocator = context.temp_allocator
	reserve(&r.codes, 1024)
	reserve(&k.groups, 512)
	reserve(&k.symbols, 2048)

	advance(&r)
	if take_word(&r) != "xkb_keymap" do return false
	if r.token == .Text do advance(&r)
	expect(&r, '{')
	for !r.bad && !taken(&r, '}') {
		section := take_word(&r)
		if r.token == .Text do advance(&r)
		expect(&r, '{')
		for !r.bad && !taken(&r, '}') {
			switch section {
			case "xkb_keycodes":
				take_code(&r)
			case "xkb_types":
				take_kind(&r)
			case "xkb_compatibility":
				take_meaning(&r)
			case "xkb_symbols":
				take_key(&r)
			case:
				skip_until(&r, ";")
			}
			expect(&r, ';')
		}
		taken(&r, ';')
	}
	if r.bad || len(k.keys) == 0 || k.count == 0 {
		delete_keymap(k)
		return false
	}
	name_modifiers(&r)
	return true
}

@(private = "file")
LAST_CODE :: 4095

@(private = "file")
take_code :: proc(r: ^Reader) {
	if r.token == .Key {
		name := take_word(r)
		expect(r, '=')
		code, ok := number(take_word(r))
		if !ok || code < 0 || code > LAST_CODE do r.bad = true
		else do r.codes[name] = u16(code)
		return
	}
	if take_word(r) == "alias" {
		name := take_word(r)
		expect(r, '=')
		if code, known := r.codes[take_word(r)]; known do r.codes[name] = code
		return
	}
	skip_until(r, ";")
}

@(private = "file")
take_kind :: proc(r: ^Reader) {
	switch take_word(r) {
	case "virtual_modifiers":
		take_virtual(r)
	case "type":
		append(&r.kind_names, take_word(r))
		kind := Kind{first = u16(len(r.levels))}
		expect(r, '{')
		for !r.bad && !taken(r, '}') {
			field := take_word(r)
			switch field {
			case "modifiers":
				expect(r, '=')
				kind.mods = take_modifiers(r)
			case "map", "preserve":
				expect(r, '[')
				mods := take_modifiers(r)
				expect(r, ']')
				expect(r, '=')
				at := -1
				for l, i in r.levels[kind.first:] do if l.mods == mods do at = int(kind.first) + i
				if at < 0 {
					at = len(r.levels)
					append(&r.levels, Level{mods = mods})
				}
				if field == "map" do r.levels[at].index = u8(take_index(r))
				else do r.levels[at].keeps = take_modifiers(r)
			case:
				skip_until(r, ";")
			}
			expect(r, ';')
		}
		kind.count = u16(len(r.levels)) - kind.first
		append(&r.kinds, kind)
		if len(r.kinds) > 255 do r.bad = true
	case:
		skip_until(r, ";")
	}
}

@(private = "file")
take_meaning :: proc(r: ^Reader) {
	switch take_word(r) {
	case "virtual_modifiers":
		take_virtual(r)
		return
	case "interpret":
		if r.token != .Word do break // The defaults
		m := Meaning{virtual = -1, match = .Any_Or_None, mods = Modifiers{0, 1, 2, 3, 4, 5, 6, 7}}
		name := take_word(r)
		m.symbol = name == "Any" ? NOTHING : symbol_named(name)
		if taken(r, '+') {
			word := take_word(r)
			expect_mods := taken(r, '(')
			if expect_mods {
				m.mods = take_modifiers(r)
				expect(r, ')')
			}
			switch word {
			case "Exactly": m.match = .Exactly
			case "AllOf":   m.match = .All
			case "NoneOf":  m.match = .None
			case "AnyOf":   m.match = .Any
			}
		}
		expect(r, '{')
		for !r.bad && !taken(r, '}') {
			switch take_word(r) {
			case "virtualModifier", "virtualMod":
				expect(r, '=')
				m.virtual = i8(modifier(r, take_word(r)))
			case "useModMapMods", "useModMap":
				expect(r, '=')
				word := take_word(r)
				m.first_only = strings.equal_fold(word, "level1") || strings.equal_fold(word, "levelone")
			case:
				skip_until(r, ";")
			}
			expect(r, ';')
		}
		append(&r.meanings, m)
		return
	}
	skip_until(r, ";")
}

@(private = "file")
code_named :: proc(r: ^Reader, name: string) -> int {
	if r.held == nil {
		last := u16(0)
		for _, code in r.codes do last = max(last, code)
		r.keymap.keys = make([]Key, int(last) + 1)
		r.held = make([]Modifiers, int(last) + 1, context.temp_allocator)
		r.acts = make([]u32, int(last) + 1, context.temp_allocator)
	}
	code, known := r.codes[name]
	return known ? int(code) : -1
}

@(private = "file")
GROUPS :: 32

@(private = "file")
take_key :: proc(r: ^Reader) {
	switch take_word(r) {
	case "virtual_modifiers":
		take_virtual(r)
		return
	case "modifier_map":
		mod := modifier(r, take_word(r))
		expect(r, '{')
		for !r.bad && !taken(r, '}') {
			is_key := r.token == .Key
			code := code_named(r, take_word(r))
			if is_key && code >= 0 && mod >= 0 do r.held[code] += {mod}
			taken(r, ',')
		}
		return
	case "key":
		if r.token != .Key do break
	case:
		skip_until(r, ";")
		return
	}
	if r.token != .Key {
		skip_until(r, ";")
		return
	}
	code := code_named(r, take_word(r))
	key: Key
	every := ""
	kinds: [GROUPS]string
	groups: [GROUPS]Group
	acts: u32
	expect(r, '{')
	for !r.bad && !taken(r, '}') {
		// A list by itself is the next group's symbols.
		word, group, indexed := "symbols", int(key.count), false
		if r.token == .Word {
			word = take_word(r)
			if taken(r, '[') {
				group, indexed = take_index(r), true
				expect(r, ']')
			}
			if taken(r, '=') {
			} else if word == "groupsClamp" {
				key.beyond = .Clamp
			}
			if group >= GROUPS {
				r.bad = true
				return
			}
		}
		switch word {
		case "symbols":
			if group >= GROUPS {
				r.bad = true
				return
			}
			groups[group] = take_symbols(r)
			key.count = max(key.count, u8(group + 1))
		case "type":
			if indexed do kinds[group] = take_word(r)
			else do every = take_word(r)
		case "actions":
			acts |= 1 << uint(group)
			skip_until(r, ",}")
		case "virtualMods":
			acts = max(u32)
			append(&r.named, Named{code, take_modifiers(r)})
		case "groupsRedirect":
			key.beyond, key.redirect = .Redirect, u8(take_index(r))
		case "groupsClamp", "groupsWrap":
			if r.token == .Word do advance(r)
		case:
			skip_until(r, ",}")
		}
		taken(r, ',')
	}
	if r.bad || code < 0 do return
	key.first = u16(len(r.groups))
	for &g, i in groups[:key.count] {
		name := kinds[i] != "" ? kinds[i] : every
		if name == "" do name = usual_kind(r, g)
		found := false
		for known, at in r.kind_names do if known == name {
			g.kind, found = u8(at), true
			break
		}
		// Without its kind, only the first symbol makes sense.
		if !found do g.count = min(g.count, 1)
		append(&r.groups, g)
	}
	r.keymap.keys[code] = key
	r.acts[code] = acts
	r.keymap.count = max(r.keymap.count, int(key.count))
}

@(private = "file")
take_symbols :: proc(r: ^Reader) -> (g: Group) {
	g.first = u32(len(r.symbols))
	expect(r, '[')
	for !r.bad && !taken(r, ']') {
		if taken(r, '{') {
			at := len(r.texts)
			append(&r.texts, 0)
			for !r.bad && !taken(r, '}') {
				append(&r.texts, symbol_named(take_word(r)))
				taken(r, ',')
			}
			count := len(r.texts) - at - 1
			r.texts[at] = Symbol(count)
			append(&r.symbols, count == 0 ? NOTHING : SEVERAL + Symbol(at))
		} else do append(&r.symbols, symbol_named(take_word(r)))
		if len(r.symbols) - int(g.first) > 255 {
			r.bad = true
			return
		}
		taken(r, ',')
	}
	g.count = u8(len(r.symbols) - int(g.first))
	return
}

// A layout leaves out the kind of a key where the symbols show it.
@(private = "file")
usual_kind :: proc(r: ^Reader, g: Group) -> string {
	list := r.symbols[g.first:][:g.count]
	at :: proc(list: []Symbol, i: int) -> rune {
		return i < len(list) ? letter(list[i]) : 0
	}
	cased :: proc(list: []Symbol, i: int) -> bool {
		// Some capitals are of two letters, and only the first is large.
		up := at(list, i + 1)
		return unicode.is_lower(at(list, i)) && unicode.to_lower(up) != up
	}
	keypad :: proc(s: Symbol) -> bool {
		return s >= 0xff80 && s <= 0xffbd
	}
	switch {
	case len(list) <= 1:
		return "ONE_LEVEL"
	case len(list) == 2:
		if cased(list, 0) do return "ALPHABETIC"
		return keypad(list[0]) || keypad(list[1]) ? "KEYPAD" : "TWO_LEVEL"
	case len(list) <= 4:
		if cased(list, 0) do return cased(list, 2) ? "FOUR_LEVEL_ALPHABETIC" : "FOUR_LEVEL_SEMIALPHABETIC"
		return keypad(list[0]) || keypad(list[1]) ? "FOUR_LEVEL_KEYPAD" : "FOUR_LEVEL"
	}
	return ""
}

// The keys show which real modifiers the named ones stand for. Then the
// kinds can do without the names.
@(private = "file")
name_modifiers :: proc(r: ^Reader) {
	for held, code in r.held {
		if held == {} do continue
		key := r.keymap.keys[code]
		for g, group in r.groups[key.first:][:key.count] {
			if r.acts[code] & (1 << uint(group)) != 0 do continue
			for s, level in r.symbols[g.first:][:g.count] {
				if s == NOTHING do continue
				m := meaning(r.meanings[:], s, held, level) or_continue
				if m.virtual >= 0 && (level == 0 && group == 0 || !m.first_only) do r.virtual[m.virtual] += held
			}
		}
	}
	for n in r.named do if n.code >= 0 {
		for m in n.mods do if m >= 8 do r.virtual[m] += r.held[n.code]
	}
	real :: proc(k: ^Keymap, mods: Modifiers) -> (all: Modifiers, ok: bool) {
		for m in mods {
			if m >= 8 && k.virtual[m] == {} do return
			all += m < 8 ? {m} : k.virtual[m]
		}
		return all, true
	}
	for &kind in r.kinds {
		for m in kind.mods do if m >= 8 do kind.mods = kind.mods - {m} + r.virtual[m]
		kept := kind.first
		for l in r.levels[kind.first:][:kind.count] {
			// Without a key for one of its modifiers, nothing can choose it.
			mods := real(r.keymap, l.mods) or_continue
			keeps, _ := real(r.keymap, l.keeps)
			r.levels[kept] = {mods, keeps, l.index}
			kept += 1
		}
		kind.count = kept - kind.first
	}
}

// The most exact one that fits
@(private = "file")
meaning :: proc(list: []Meaning, s: Symbol, held: Modifiers, level: int) -> (best: Meaning, found: bool) {
	rank := 100
	for m in list {
		if m.symbol != s && m.symbol != NOTHING do continue
		mods := m.first_only && level != 0 ? {} : held
		fits: bool
		switch m.match {
		case .Exactly:     fits = m.mods == mods
		case .All:         fits = m.mods <= mods
		case .None:        fits = m.mods & mods == {}
		case .Any:         fits = m.mods & mods != {}
		case .Any_Or_None: fits = mods == {} || m.mods & mods != {}
		}
		at := int(m.match) + (m.symbol == NOTHING ? 10 : 0)
		if fits && at < rank do best, found, rank = m, true, at
	}
	return
}
