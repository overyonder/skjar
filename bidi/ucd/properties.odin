// UAX #9 and Arabic joining use the same range lookup.
package ucd

Class :: enum u8 {
	L, R, AL, EN, AN, ES, ET, CS, NSM, ON, WS, S, B,
	LRI, RLI, FSI, PDI, BN, LRE, RLE, LRO, RLO, PDF,
}

Join :: enum u8 {U, R, L, D, C, T}

Bracket :: enum u8 {None, Open, Close}

Properties :: bit_field u16 {
	kind:     Class   | 5, // Original bidi class
	join:     Join    | 3, // Logical connections
	bracket:  Bracket | 2, // Bidi_Paired_Bracket_Type
	mirrored: bool    | 1, // Has a mirror code point
}

// The high 21 bits hold the start of the run.
SHIFT :: 11
