module vjvm

// Build a minimal class file programmatically to exercise the parser.
fn bytes_u16(v int) []u8 { return [u8(v >> 8), u8(v)] }

fn bytes_u32(v int) []u8 { return [u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)] }

fn cp_utf8_bytes(s string) []u8 {
	raw := s.bytes()
	return [u8(1), ...bytes_u16(raw.len), ...raw]
}

fn make_hello_class() []u8 {
	mut b := []u8{}
	b << ...bytes_u32(0xcafebabe) // magic
	b << ...bytes_u16(0) // minor
	b << ...bytes_u16(61) // major
	// constant pool (count includes slot 0)
	b << ...bytes_u16(6) // #1..#5 used, count 6
	// #1: Utf8 "Hello"
	b << ...cp_utf8_bytes('Hello')
	// #2: Class #1
	b << u8(7)
	b << ...bytes_u16(1)
	// #3: Long (2 slots: #3+#4)
	b << u8(5)
	b << ...bytes_u32(0)
	b << ...bytes_u32(42)
	// #5: Utf8 "java/lang/Object"
	b << ...cp_utf8_bytes('java/lang/Object')
	// access flags: public
	b << ...bytes_u16(0x0021)
	// this_class #2, super_class 0 (Object synthesized)
	b << ...bytes_u16(2)
	b << ...bytes_u16(0)
	// interfaces: 0
	b << ...bytes_u16(0)
	// fields: 0
	b << ...bytes_u16(0)
	// methods: 0
	b << ...bytes_u16(0)
	// class attributes: 0
	b << ...bytes_u16(0)
	return b
}

fn test_parse_minimal_class() {
	jc := parse_class(make_hello_class())!
	assert jc.name == 'Hello'
	assert jc.super_name == ''
	assert jc.major == 61
	assert jc.methods.len == 0
	assert jc.fields.len == 0
	assert jc.constants.len == 6
	assert jc.constants[1].kind == .utf8
	assert jc.constants[1].s == 'Hello'
	assert jc.constants[2].kind == .class
	assert jc.constants[2].s == 'Hello'
	assert jc.constants[3].kind == .long
	assert jc.constants[3].i == 42
	assert jc.constants[4].kind == .empty // phantom long slot
	assert jc.constants[5].kind == .utf8
}

fn test_parse_bad_magic() {
	mut b := make_hello_class()
	b[3] = 0xBA
	if _ := parse_class(b) {
		assert false, 'bad magic must fail'
	} else {
		assert err is VmError
	}
}

fn test_parse_newer_version() {
	mut b := make_hello_class()
	b[6] = 62 // major 62
	if _ := parse_class(b) {
		assert false, 'version 62 must fail'
	} else {
		assert err is VmError
	}
}

fn test_forward_references_resolve() {
	// #1 = Methodref #2.#3, #2 = Class #4, #3 = NameAndType #5.#6 (forward refs)
	mut b := []u8{}
	b << ...bytes_u32(0xcafebabe)
	b << ...bytes_u16(0)
	b << ...bytes_u16(61)
	b << ...bytes_u16(9) // cp count: #1..#8
	// #1 Methodref
	b << u8(10)
	b << ...bytes_u16(2)
	b << ...bytes_u16(3)
	// #2 Class -> #4 (forward)
	b << u8(7)
	b << ...bytes_u16(4)
	// #3 NameAndType -> #5:#6 (forward)
	b << u8(12)
	b << ...bytes_u16(5)
	b << ...bytes_u16(6)
	// #4 Utf8 "A"
	b << ...cp_utf8_bytes('A')
	// #5 Utf8 "init"
	b << ...cp_utf8_bytes('init')
	// #6 Utf8 "()V"
	b << ...cp_utf8_bytes('()V')
	// #7 Utf8 "B"
	b << ...cp_utf8_bytes('B')
	// #8 Utf8 "(II)I"
	b << ...cp_utf8_bytes('(II)I')
	b << ...bytes_u16(0x0021)
	b << ...bytes_u16(2) // this = #2 (class A)
	b << ...bytes_u16(0)
	b << ...bytes_u16(0)
	b << ...bytes_u16(0)
	b << ...bytes_u16(0)
	b << ...bytes_u16(0)
	jc := parse_class(b)!
	// forward references resolved by the deferred pass
	assert jc.constants[1].cls == 'A'
	assert jc.constants[1].s == 'init'
	assert jc.constants[1].desc == '()V'
	assert jc.constants[2].s == 'A'
	assert jc.constants[3].s == 'init'
	assert jc.constants[3].desc == '()V'
}
