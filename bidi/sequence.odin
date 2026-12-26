package bidi

@(private)
strong :: proc(k: Class) -> Class {
	#partial switch k {
	case .L:          return .L
	case .R, .EN, .AN: return .R
	case:             return .ON
	}
}

@(private)
sequence :: proc(
	line: []Character,
	run: []i32,
	level: u8,
	sos, eos: Class,
) {
	// W1–W3. Keep an AL distinct until the last European
	// digit that follows it has been classified.
	prev, last := sos, sos
	for at in run {
		c := &line[at]
		k := c.kind
		if k == .NSM do k = prev
		prev = k
		if isolates(k) || k == .PDI do prev = .ON
		#partial switch k {
		case .AL, .R, .L:
			last = k
			if k == .AL do k = .R
		case .EN:
			if last == .AL do k = .AN
		}
		c.kind = k
	}
	// W4. Only a single separator can join two numbers.
	for i := 1; i+1 < len(run); i += 1 {
		k := line[run[i]].kind
		if k != .ES && k != .CS do continue
		a, b := line[run[i-1]].kind, line[run[i+1]].kind
		if a == b && (a == .EN || k == .CS && a == .AN) {
			line[run[i]].kind = a
		}
	}
	// W5–W6. A terminator group touches either end.
	for i := 0; i < len(run); {
		c := &line[run[i]]
		if c.kind != .ET {
			if c.kind == .ES || c.kind == .CS do c.kind = .ON
			i += 1
			continue
		}
		start := i
		for i < len(run) && line[run[i]].kind == .ET do i += 1
		touches := start > 0 && line[run[start-1]].kind == .EN ||
		           i < len(run) && line[run[i]].kind == .EN
		for at in run[start:i] {
			line[at].kind = touches ? .EN : .ON
		}
	}
	// W7. A European number in a Latin phrase is L.
	last = sos
	has_pairs := false
	for at in run {
		c := &line[at]
		if c.kind == .R || c.kind == .L do last = c.kind
		if c.kind == .EN && last == .L do c.kind = .L
		has_pairs |= c.props.bracket == .Open
	}
	embedding := direction(level)
	if has_pairs do brackets(line, run, sos, embedding)
	// N1–N2. A neutral sequence between opposite directions
	// takes its surrounding level.
	last = sos
	start := 0
	for i in 0 ..= len(run) {
		next := i == len(run) ? eos : strong(line[run[i]].kind)
		if next == .ON do continue
		k := last == next ? last : embedding
		for at in run[start:i] do line[at].kind = k
		start, last = i+1, next
	}
	// I1–I2. Numbers always have an even level.
	for at in run {
		c := &line[at]
		if embedding == .R {
			c.level = level + u8(c.kind != .R)
		} else {
			c.level = level + u8(c.kind != .L) +
			          u8(c.kind == .EN || c.kind == .AN)
		}
	}
}

@(private)
canonical :: proc(code: rune) -> rune {
	if code == 0x2329 || code == 0x232A do return code + 0x0CDF
	return code
}

// BD16. Pair only brackets still classified as neutrals.
// UAX #9 limits this search to 63 unclosed brackets.
@(private)
brackets :: proc(
	line: []Character,
	run: []i32,
	sos, embedding: Class,
) {
	opens: [63]int
	n := 0
	for at, i in run {
		c := &line[at]
		if c.kind != .ON do continue
		if c.props.bracket == .Open {
			if n == len(opens) do break
			opens[n], n = i, n+1
		} else if c.props.bracket == .Close {
			want := canonical(mirror(c.code))
			#reverse for j, k in opens[:n] {
				open := &line[run[j]]
				if canonical(open.code) != want do continue
				open.paired, n = i32(i), k
				break
			}
		}
	}
	// N0. Resolve in order of opening. An enclosed strong
	// matching the embedding wins. Otherwise, any strong
	// inside a pair directs us to the preceding strong type.
	last := sos
	for at, i in run {
		c := &line[at]
		if k := strong(c.kind); k != .ON do last = k
		if c.props.bracket != .Open || c.paired < 0 do continue
		end := int(c.paired)
		found := Class.ON
		for j in run[i+1:end] {
			if k := strong(line[j].kind); k != .ON {
				found = k
				if k == embedding do break
			}
		}
		if found == .ON do continue
		if found == embedding do last = embedding
		for side in ([2]int{i, end}) {
			line[run[side]].kind = last
			for j in run[side+1:] {
				if line[j].props.kind != .NSM do break
				line[j].kind = last
			}
		}
	}
}
