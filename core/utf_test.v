module core

fn test_mutf8_decode() {
	// plain ASCII
	assert mutf8_decode([u8(`a`), u8(`b`)]) == [u16(97), u16(98)]
	// NUL as 0xC0 0x80 (JVMS 4.4.7)
	units := mutf8_decode([u8(0xC0), u8(0x80)])
	assert units == [u16(0)]
	// two-byte sequence: U+00E9 (é)
	e9 := mutf8_decode([u8(0xC3), u8(0xA9)])
	assert e9 == [u16(0xE9)]
	// three-byte: U+4E2D (中)
	zh := mutf8_decode([u8(0xE4), u8(0xB8), u8(0xAD)])
	assert zh == [u16(0x4E2D)]
	// supplementary char as surrogate pair (U+1F600 = ED A0 BD ED B8 80)
	sur := mutf8_decode([u8(0xED), u8(0xA0), u8(0xBD), u8(0xED), u8(0xB8), u8(0x80)])
	assert sur.len == 2
	assert sur[0] == 0xD83D
	assert sur[1] == 0xDE00
}

fn test_units_roundtrip() {
	s := 'héllo 世界 😀'
	units := string_to_units(s)
	// 😀 encodes as a surrogate pair: 5 ascii+2byte chars + space + 2 CJK + space + 2 units
	assert units.len == 11
	back := units_to_string(units)
	assert back == s
}

fn test_lone_surrogate_replacement() {
	// lone high surrogate becomes U+FFFD on conversion to a V string
	units := [u16(0xD800), u16(65)]
	s := units_to_string(units)
	assert s.runes().len == 2
}

fn test_string_to_units_ascii() {
	units := string_to_units('abc')
	assert units == [u16(97), u16(98), u16(99)]
}

fn test_units_key_lossless() {
	a := [u16(0xD800)]
	b := [u16(0xDC00)]
	assert units_key(a) != units_key(b)
}

fn test_string_hash() {
	// String.hashCode: s[0]*31^(n-1) + ...
	assert java_string_hash(string_to_units('')) == 0
	assert java_string_hash(string_to_units('a')) == 97
	// "ab" = 97*31 + 98
	assert java_string_hash(string_to_units('ab')) == 97 * 31 + 98
}
