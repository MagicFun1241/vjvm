module core

// Charset codecs: UTF-8, US-ASCII, ISO-8859-1, UTF-16 (BOM-detecting),
// UTF-16LE/BE. Malformed input replaces with U+FFFD (Java REPLACE action).

pub fn charset_encode(units []u16, name string) ![]u8 {
	n := normalize_charset_name(name) or {
		return VmError{ kind: .unsupported, message: 'no charset ${name}', offset: -1 }
	}
	mut out := []u8{}
	match n {
		'UTF-8' {
			mut i := 0
			for i < units.len {
				u := units[i]
				if u < 0x80 {
					out << u8(u)
					i++
				} else if u < 0x800 {
					out << u8(0xC0 | u >> 6)
					out << u8(0x80 | u & 0x3F)
					i++
				} else if u >= 0xD800 && u < 0xDC00 && i + 1 < units.len && units[i + 1] >= 0xDC00
					&& units[i + 1] < 0xE000 {
					// surrogate pair -> 4-byte sequence
					cp := (u32(u) - 0xD800) << 10 + u32(units[i + 1]) - 0xDC00 + 0x10000
					out << u8(0xF0 | cp >> 18)
					out << u8(0x80 | cp >> 12 & 0x3F)
					out << u8(0x80 | cp >> 6 & 0x3F)
					out << u8(0x80 | cp & 0x3F)
					i += 2
				} else if u < 0x10000 {
					out << u8(0xE0 | u >> 12)
					out << u8(0x80 | u >> 6 & 0x3F)
					out << u8(0x80 | u & 0x3F)
					i++
				} else {
					out << u8(0x3F)
					i++
				}
			}
			return out
		}
		'US-ASCII' {
			for u in units {
				out << if u < 0x80 { u8(u) } else { u8(0x3F) }
			}
			return out
		}
		'ISO-8859-1' {
			for u in units {
				out << if u < 0x100 { u8(u) } else { u8(0x3F) }
			}
			return out
		}
		'UTF-16LE' {
			for u in units {
				out << u8(u & 0xFF)
				out << u8(u >> 8)
			}
			return out
		}
		'UTF-16BE' {
			for u in units {
				out << u8(u >> 8)
				out << u8(u & 0xFF)
			}
			return out
		}
		'UTF-16' {
			// Java: big-endian with a BOM prefix
			out << 0xFE
			out << 0xFF
			for u in units {
				out << u8(u >> 8)
				out << u8(u & 0xFF)
			}
			return out
		}
		else {
			return VmError{ kind: .unsupported, message: 'no charset ${name}', offset: -1 }
		}
	}
}

pub fn charset_decode(data []u8, name string, strip_bom bool) ![]u16 {
	n := normalize_charset_name(name) or {
		return VmError{ kind: .unsupported, message: 'no charset ${name}', offset: -1 }
	}
	mut d := data
	if strip_bom && n == 'UTF-8' && d.len >= 3 && d[0] == 0xEF && d[1] == 0xBB && d[2] == 0xBF {
		d = d[3..]
	}
	mut out := []u16{}
	match n {
		'UTF-8' {
			mut i := 0
			for i < d.len {
				b0 := d[i]
				if b0 < 0x80 {
					out << u16(b0)
					i++
				} else if b0 & 0xE0 == 0xC0 && i + 1 < d.len {
					out << u16(u32(b0 & 0x1F) << 6 | u32(d[i + 1] & 0x3F))
					i += 2
				} else if b0 & 0xF0 == 0xE0 && i + 2 < d.len {
					cp := u32(b0 & 0x0F) << 12 | u32(d[i + 1] & 0x3F) << 6 | u32(d[i + 2] & 0x3F)
					out << u16(cp)
					i += 3
				} else if b0 & 0xF8 == 0xF0 && i + 3 < d.len {
					cp := u32(b0 & 0x07) << 18 | u32(d[i + 1] & 0x3F) << 12 | u32(d[i + 2] & 0x3F) << 6 | u32(d[i + 3] & 0x3F)
					// UTF-16 surrogate pair
					v := u32(cp - 0x10000)
					out << u16(0xD800 + v >> 10)
					out << u16(0xDC00 + v & 0x3FF)
					i += 4
				} else {
					out << 0xFFFD
					i++
				}
			}
			return out
		}
		'US-ASCII' {
			for b in d {
				out << if b < 0x80 { u16(b) } else { u16(0x3F) }
			}
			return out
		}
		'ISO-8859-1' {
			for b in d {
				out << u16(b)
			}
			return out
		}
		'UTF-16LE' {
			mut i := 0
			for i + 1 < d.len {
				out << u16(d[i]) | u16(d[i + 1]) << 8
				i += 2
			}
			return out
		}
		'UTF-16BE' {
			mut i := 0
			for i + 1 < d.len {
				out << u16(d[i]) << 8 | u16(d[i + 1])
				i += 2
			}
			return out
		}
		'UTF-16' {
			// BOM detection: FF FE = LE, FE FF = BE, default BE (Java spec)
			if d.len >= 2 && d[0] == 0xFF && d[1] == 0xFE {
				return charset_decode(d[2..], 'UTF-16LE', false)!
			}
			if d.len >= 2 && d[0] == 0xFE && d[1] == 0xFF {
				return charset_decode(d[2..], 'UTF-16BE', false)!
			}
			return charset_decode(d, 'UTF-16BE', false)!
		}
		else {
			return VmError{ kind: .unsupported, message: 'no charset ${name}', offset: -1 }
		}
	}
}

// normalize_charset_name maps aliases/case to canonical names.
pub fn normalize_charset_name(name string) ?string {
	n := name.replace('_', '-').to_lower()
	return match n {
		'utf-8', 'utf8' { 'UTF-8' }
		'us-ascii', 'ascii' { 'US-ASCII' }
		'iso-8859-1', 'latin1', 'latin-1' { 'ISO-8859-1' }
		'utf-16', 'utf16' { 'UTF-16' }
		'utf-16le' { 'UTF-16LE' }
		'utf-16be' { 'UTF-16BE' }
		else { none }
	}
}
