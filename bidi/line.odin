/*
Resolve the visual order of one paragraph of a single line
using UAX #9. The input stays in logical order. Indexes, levels
and byte offsets still name the original, unmodified text.
*/
package bidi

import "core:slice"
import "ucd"

Class :: ucd.Class

Direction :: enum u8 {
	Left,
	Right,
	Auto,
}

Character :: struct {
	code:     rune,           // Logical code point
	paired:   i32,            // Isolate or bracket partner
	props:    ucd.Properties, // Immutable throughout layout
	kind:     Class,          // Resolved type
	explicit: u8,             // Before implicit level changes
	level:    u8,             // Final embedding, or REMOVED
}

REMOVED :: 255

// The UCD stores 21-bit code points in the high bits. The
// character classes below them apply up to the next change.
@(private)
ranges := #load("ranges.bin", []u32le)
@(private)
mirrors := #load("mirrors.bin", []u32le)

character :: proc(code: rune) -> Character {
	key := u32le((u32(code)+1)<<ucd.SHIFT)
	i, _ := slice.binary_search(ranges, key)
	flags := u16(ranges[i-1]) & ((1<<ucd.SHIFT)-1)
	return {code = code, props = transmute(ucd.Properties)flags}
}

// L4. All mirror targets themselves have a mirror.
mirror :: proc(code: rune) -> rune {
	key := u32le(code<<ucd.SHIFT)
	i, _ := slice.binary_search(mirrors, key)
	if i == len(mirrors) ||
	   rune(mirrors[i]>>ucd.SHIFT) != code {
		return code
	}
	paired := mirrors[i] & ((1<<ucd.SHIFT)-1)
	return rune(mirrors[paired]>>ucd.SHIFT)
}

@(private)
isolates :: proc(kind: Class) -> bool {
	return kind >= .LRI && kind <= .FSI
}

// P2, P3 and X5c. Thread the active isolates through their
// initiators, consuming the first strong character just once.
@(private)
base_direction :: proc(
	line: []Character,
	base: Direction,
) -> Direction {
	base := base
	open := i32(-1)
	for &c, i in line {
		c.kind, c.paired, c.level = c.props.kind, -1, REMOVED
		#partial switch c.kind {
		case .LRI, .RLI, .FSI:
			c.paired, open = open, i32(i)
		case .PDI:
			if open < 0 do continue
			next := line[open].paired
			line[open].paired, open = i32(i), next
		case .L, .R, .AL:
			if open >= 0 {
				if line[open].kind == .FSI {
					line[open].kind = c.kind == .L ? .LRI : .RLI
				}
			} else if base == .Auto {
				base = c.kind == .L ? .Left : .Right
			}
		}
	}
	for open >= 0 {
		next := line[open].paired
		line[open].paired, open = -1, next
	}
	return base == .Auto ? .Left : base
}

// X1–X9. Embeddings stop at level 125. Even ignored pushes
// must be counted so PDF and PDI unwind the right scope.
@(private)
embed :: proc(line: []Character, base: u8) {
	Status :: struct {
		level:    u8,
		override: Class,
		isolate:  bool,
	}
	stack: [126]Status
	stack[0] = {base, .ON, false}
	top, nested, excess, skipped := 0, 0, 0, 0
	for &c in line {
		scope := stack[top]
		k := c.kind
		#partial switch k {
		case .RLE, .RLO, .RLI, .LRE, .LRO, .LRI, .FSI:
			isolate := isolates(k)
			right := k == .RLE || k == .RLO || k == .RLI
			level := scope.level + 1
			if (level&1 != 0) != right do level += 1
			if level < len(stack) && excess+skipped == 0 {
				mode: Class = .ON
				if k == .RLO do mode = .R
				if k == .LRO do mode = .L
				top += 1
				stack[top] = {level, mode, isolate}
				nested += int(isolate)
			} else if isolate {
				skipped += 1
			} else if skipped == 0 {
				excess += 1
			}
		case .PDF:
			if skipped > 0 do continue
			if excess > 0 do excess -= 1
			else if top > 0 && !scope.isolate do top -= 1
			continue
		case .PDI:
			if skipped > 0 {
				skipped -= 1
			} else if nested > 0 {
				excess = 0
				for !stack[top].isolate do top -= 1
				nested -= 1
				top -= 1
				scope = stack[top]
			}
		case .B:
			scope = stack[0]
		case:
		}
		c.explicit = scope.level
		if scope.override != .ON do c.kind = scope.override
	}
}

@(private)
direction :: proc(level: u8) -> Class {
	return level&1 != 0 ? .R : .L
}

// X10. The scratch indexes hold a single isolating run
// sequence first and the visual order of the line last.
resolve :: proc(
	line: []Character,
	order: []i32,
	base := Direction.Auto,
) -> (count: int, level: u8) {
	assert(len(order) >= len(line))
	level = u8(base_direction(line, base))
	embed(line, level)
	prev := level
	for c, i in line {
		if c.props.kind >= .BN do continue
		before := prev
		prev = c.explicit
		if c.level != REMOVED do continue
		n, j := 0, i
		after := level
		for j < len(line) {
			item := line[j]
			if item.props.kind >= .BN {
				j += 1
				continue
			}
			if item.explicit != c.explicit {
				if !isolates(line[order[n-1]].props.kind) {
					after = item.explicit
				}
				break
			}
			order[n], n = i32(j), n+1
			j += 1
			if isolates(item.props.kind) && item.paired >= 0 {
				for j < int(item.paired) && line[j].props.kind >= .BN {
					j += 1
				}
				if j < int(item.paired) && line[j].explicit != c.explicit {
					j = int(item.paired)
				}
			}
		}
		sos := direction(max(c.explicit, before))
		eos := direction(max(c.explicit, after))
		sequence(line, order[:n], c.explicit, sos, eos)
	}
	// L1. Trailing spaces reset to paragraph direction.
	reset := true
	highest: u8
	#reverse for &c in line {
		if c.level == REMOVED do continue
		#partial switch c.props.kind {
		case .S, .B:
			reset = true
		case .WS, .LRI, .RLI, .FSI, .PDI:
		case:
			reset = false
		}
		if reset do c.level = level
		highest = max(c.level, highest)
	}
	for c, i in line {
		if c.level == REMOVED do continue
		order[count] = i32(i)
		count += 1
	}
	// L2. Reverse contiguous ranges down to the lowest
	// odd level. Even levels above them cancel out in pairs.
	for h := highest; h > 0; h -= 1 {
		first := 0
		for i in 0 ..= count {
			if i < count && line[order[i]].level >= h do continue
			if i-first > 1 do slice.reverse(order[first:i])
			first = i+1
		}
	}
	return
}
