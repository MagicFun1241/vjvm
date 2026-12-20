module core

import compress.deflate

// Minimal ZIP reader sufficient for JAR classpath entries: central-directory
// walk (stored + raw-deflate methods). No ZIP64, no encryption.

pub struct JarEntry {
pub:
	name        string
	method      u16
	comp_size   u32
	uncomp_size u32
	offset      u32 // local file header offset
	is_dir      bool
}

pub struct JarFile {
pub mut:
	entries map[string]JarEntry
	order   []string
}

const zip_cd_sig = 0x02014b50
const zip_local_sig = 0x04034b50

// read_jar parses a ZIP/JAR central directory from in-memory bytes.
pub fn read_jar(data []u8) !&JarFile {
	eocd := find_eocd(data)!
	$if debug_vm ? {
		eprintln('read_jar: eocd=${eocd} len=${data.len}')
	}
	mut count := int(u16_at(data, eocd + 10))
	// treat cd_size/cd_offset as u32 little-endian
	cd_size := u32_at(data, eocd + 12)
	mut pos := int(u32_at(data, eocd + 16))
	cd_end := pos + int(cd_size)
	$if debug_vm ? {
		eprintln('read_jar: count=${count} cd_size=${cd_size} pos=${pos} cd_end=${cd_end}')
	}
	// ZIP64 jars are out of scope; a zero count with entries present suggests it
	if count == 0xffff || count == 0 {
		count = 0x7fff // walk until cd_end regardless
	}
	mut jf := &JarFile{ entries: map[string]JarEntry{} }
	for pos + 46 <= cd_end && int(u32_at(data, pos)) == zip_cd_sig {
		method := u16_at(data, pos + 10)
		comp_size := u32_at(data, pos + 20)
		uncomp_size := u32_at(data, pos + 24)
		name_len := int(u16_at(data, pos + 28))
		extra_len := int(u16_at(data, pos + 30))
		comment_len := int(u16_at(data, pos + 32))
		offset := u32_at(data, pos + 42)
		if pos + 46 + name_len > data.len {
			break
		}
		name_bytes := data[pos + 46..pos + 46 + name_len]
		name := name_bytes.bytestr()
		if name.len > 0 && name.ends_with('/') {
			jf.entries[name] = JarEntry{ name: name, is_dir: true }
			jf.order << name
		} else {
			jf.entries[name] = JarEntry{ name: name, method: method, comp_size: comp_size, uncomp_size: uncomp_size, offset: offset }
			jf.order << name
		}
		pos += 46 + name_len + extra_len + comment_len
	}
	return jf
}

// entry_bytes decompresses and returns one entry (stored or deflate).
pub fn (j &JarFile) entry_bytes(jar_data []u8, name string) ![]u8 {
	e := j.entries[name] or { return VmError{ kind: .io, message: 'no jar entry: ${name}', offset: -1 } }
	if e.is_dir {
		return []u8{}
	}
	off := int(e.offset)
	if off + 30 > jar_data.len || int(u32_at(jar_data, off)) != zip_local_sig {
		return VmError{ kind: .io, message: 'bad local header for ${name}', offset: -1 }
	}
	lname_len := int(u16_at(jar_data, off + 26))
	lextra_len := int(u16_at(jar_data, off + 28))
	start := off + 30 + lname_len + lextra_len
	end := start + int(e.comp_size)
	if end > jar_data.len {
		return VmError{ kind: .io, message: 'truncated jar entry ${name}', offset: -1 }
	}
	raw := jar_data[start..end].clone()
	if e.method == 0 {
		return raw
	}
	if e.method == 8 {
		res := deflate.decompress_raw_with_consumed(raw)!
		return res.decoded
	}
	return VmError{ kind: .unsupported, message: 'unsupported jar compression method ${e.method} for ${name}', offset: -1 }
}

fn u16_at(data []u8, i int) u16 {
	return u16(data[i]) | (u16(data[i + 1]) << 8)
}

fn u32_at(data []u8, i int) u32 {
	return u32(data[i]) | (u32(data[i + 1]) << 8) | (u32(data[i + 2]) << 16) | (u32(data[i + 3]) << 24)
}

// find_eocd scans backwards for the End Of Central Directory record
fn find_eocd(data []u8) !int {
	min_eocd := 22
	max_back := 66000
	start := if data.len > max_back { data.len - max_back } else { 0 }
	mut i := data.len - min_eocd
	for i >= start {
		if data[i] == 0x50 && data[i + 1] == 0x4b && data[i + 2] == 0x05 && data[i + 3] == 0x06 {
			comment_len := int(u16_at(data, i + 20))
			if i + min_eocd + comment_len == data.len {
				return i
			}
		}
		i--
	}
	return VmError{ kind: .io, message: 'zip end-of-central-directory not found', offset: -1 }
}
