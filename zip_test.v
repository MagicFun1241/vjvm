module vjvm

// little-endian writers (ZIP byte order)
fn z_u16(v int) []u8 { return [u8(v), u8(v >> 8)] }

fn z_u32(v int) []u8 { return [u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)] }

fn make_hello_class_bytes() []u8 {
	// big-endian classfile helpers
	be16 := fn (v int) []u8 { return [u8(v >> 8), u8(v)] }
	be32 := fn (v int) []u8 { return [u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)] }
	mut b := []u8{}
	b << ...be32(0xcafebabe)
	b << ...be16(0)
	b << ...be16(61)
	b << ...be16(6)
	raw := 'Hello'.bytes()
	b << [u8(1), ...be16(raw.len), ...raw]
	b << [u8(7), ...be16(1)]
	b << [u8(5), ...be32(0), ...be32(42)]
	raw2 := 'java/lang/Object'.bytes()
	b << [u8(1), ...be16(raw2.len), ...raw2]
	b << ...be16(0x0021)
	b << ...be16(2)
	b << ...be16(0)
	b << ...be16(0)
	b << ...be16(0)
	b << ...be16(0)
	b << ...be16(0)
	return b
}

// A tiny stored-entry (method 0) ZIP assembled by hand.
fn make_minimal_zip() []u8 {
	name := 'dir/Hello.class'
	data := make_hello_class_bytes()
	mut b := []u8{}
	// local file header
	b << [u8(0x50), u8(0x4b), u8(0x03), u8(0x04)]
	b << ...z_u16(20) // version
	b << ...z_u16(0) // flags
	b << ...z_u16(0) // method stored
	b << ...z_u16(0) // mtime
	b << ...z_u16(0x21) // mdate
	b << ...z_u32(0) // crc
	b << ...z_u32(data.len)
	b << ...z_u32(data.len)
	b << ...z_u16(name.len)
	b << ...z_u16(0) // extra len
	b << ...name.bytes()
	b << ...data
	local_end := b.len
	// central directory
	b << [u8(0x50), u8(0x4b), u8(0x01), u8(0x02)]
	b << ...z_u16(20) // version made by
	b << ...z_u16(20) // version needed
	b << ...z_u16(0) // flags
	b << ...z_u16(0) // method
	b << ...z_u16(0) // mtime
	b << ...z_u16(0x21) // mdate
	b << ...z_u32(0) // crc
	b << ...z_u32(data.len)
	b << ...z_u32(data.len)
	b << ...z_u16(name.len)
	b << ...z_u16(0) // extra
	b << ...z_u16(0) // comment
	b << ...z_u16(0) // disk
	b << ...z_u16(0) // internal attrs
	b << ...z_u32(0) // external attrs
	b << ...z_u32(0) // local header offset
	b << ...name.bytes()
	cd_size := b.len - local_end
	// EOCD
	b << [u8(0x50), u8(0x4b), u8(0x05), u8(0x06)]
	b << ...z_u16(0) // disk
	b << ...z_u16(0) // cd disk
	b << ...z_u16(1) // entries this disk
	b << ...z_u16(1) // entries total
	b << ...z_u32(cd_size)
	b << ...z_u32(local_end)
	b << ...z_u16(0) // comment len
	return b
}

fn test_zip_stored_entry() {
	zip := make_minimal_zip()
	jf := read_jar(zip)!
	assert jf.order.len == 1
	assert jf.order[0] == 'dir/Hello.class'
	data := jf.entry_bytes(zip, 'dir/Hello.class')!
	assert data.len > 0
	assert parse_class(data)!.name == 'Hello'
	if _ := jf.entry_bytes(zip, 'nope.class') {
		assert false, 'missing entry must fail'
	} else {
		assert err is VmError
	}
}

fn test_classloader_directory_and_bytes() {
	mut l := new_loader([]string{})!
	l.add_bytes('com/example/Foo', make_hello_class_bytes())
	data := l.load_bytes('com/example/Foo')!
	assert parse_class(data)!.name == 'Hello'
	if _ := l.load_bytes('com/example/Bar') {
		assert false, 'missing class must fail'
	} else {
		assert err is VmError
	}
}

fn test_classloader_parent_chain() {
	mut parent := new_loader([]string{})!
	parent.add_bytes('a/B', make_hello_class_bytes())
	mut child := new_loader([]string{})!
	child.parent = parent
	data := child.load_bytes('a/B')!
	assert data.len > 0
}
