module core

// UTF-16 <-> UTF-8 conversions. The Java universe keeps strings as []u16
// (UTF-16 code units, lone surrogates allowed). Conversions to V strings
// (UTF-8) replace lone surrogates with U+FFFD; non-BMP runes become surrogate
// pairs when going the other way.

pub fn utf8_encode(mut out []u8, cp u32) {
	if cp < 0x80 {
		out << u8(cp)
	} else if cp < 0x800 {
		out << u8(0xC0 | (cp >> 6))
		out << u8(0x80 | (cp & 0x3F))
	} else if cp < 0x10000 {
		out << u8(0xE0 | (cp >> 12))
		out << u8(0x80 | ((cp >> 6) & 0x3F))
		out << u8(0x80 | (cp & 0x3F))
	} else {
		out << u8(0xF0 | (cp >> 18))
		out << u8(0x80 | ((cp >> 12) & 0x3F))
		out << u8(0x80 | ((cp >> 6) & 0x3F))
		out << u8(0x80 | (cp & 0x3F))
	}
}

// units_to_string converts UTF-16 code units to a V string. Proper surrogate
// pairs are combined; lone surrogates become U+FFFD.
pub fn units_to_string(units []u16) string {
	mut out := []u8{cap: units.len}
	mut i := 0
	for i < units.len {
		u := units[i]
		mut cp := u32(u)
		if u >= 0xD800 && u <= 0xDBFF && i + 1 < units.len && units[i + 1] >= 0xDC00
			&& units[i + 1] <= 0xDFFF {
			cp = 0x10000 + ((u32(u) - 0xD800) << 10) + (u32(units[i + 1]) - 0xDC00)
			i += 2
		} else {
			if u >= 0xD800 && u <= 0xDFFF {
				cp = 0xFFFD
			}
			i++
		}
		utf8_encode(mut out, cp)
	}
	return out.bytestr()
}

// string_to_units converts a V string (UTF-8) to UTF-16 code units. Runes
// outside the BMP are encoded as surrogate pairs; invalid bytes become U+FFFD.
pub fn string_to_units(s string) []u16 {
	mut units := []u16{cap: s.len}
	data := s.bytes()
	mut i := 0
	for i < data.len {
		b := data[i]
		mut cp := u32(0)
		mut n := 1
		if b < 0x80 {
			cp = u32(b)
		} else if b < 0xE0 {
			n = 2
			cp = u32(b & 0x1F)
		} else if b < 0xF0 {
			n = 3
			cp = u32(b & 0x0F)
		} else {
			n = 4
			cp = u32(b & 0x07)
		}
		if i + n > data.len {
			units << u16(0xFFFD)
			break
		}
		for k := 1; k < n; k++ {
			cp = (cp << 6) | u32(data[i + k] & 0x3F)
		}
		if n == 1 {
			units << u16(cp)
		} else if cp < 0x10000 {
			units << u16(cp)
		} else {
			v := cp - 0x10000
			units << u16(0xD800 + (v >> 10))
			units << u16(0xDC00 + (v & 0x3FF))
		}
		i += n
	}
	return units
}

// mutf8_decode decodes the JVM's modified UTF-8 (JVMS 4.4.7): NUL is encoded
// as 0xC0 0x80, supplementary characters appear as two 3-byte surrogate
// sequences. The result keeps surrogates as individual u16 units.
pub fn mutf8_decode(data []u8) []u16 {
	mut units := []u16{cap: data.len}
	mut i := 0
	for i < data.len {
		b := data[i]
		if b < 0x80 {
			units << u16(b)
			i++
		} else if b < 0xE0 {
			if i + 1 >= data.len {
				break
			}
			cp := (u32(b & 0x1F) << 6) | u32(data[i + 1] & 0x3F)
			units << u16(cp)
			i += 2
		} else {
			if i + 2 >= data.len {
				break
			}
			cp := (u32(b & 0x0F) << 12) | (u32(data[i + 1] & 0x3F) << 6) | u32(data[i + 2] & 0x3F)
			units << u16(cp)
			i += 3
		}
	}
	return units
}

pub fn java_string_hash(units []u16) i64 {
	mut h := i64(0)
	for u in units {
		h = jint(31 * h + i64(u))
	}
	return h
}
