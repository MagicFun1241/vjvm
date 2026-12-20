module core

fn test_value_constructors() {
	assert int_value(3).i == 3
	assert int_value(3).kind == .int
	assert long_value(-4).kind == .long
	assert float_value(1.5).f == 1.5
	assert double_value(2.5).kind == .double
	assert bool_value(true).i == 1
	assert null_value().ref.id == 0
	assert char_value(65).i == 65
	assert is_cat2(.long)
	assert is_cat2(.double)
	assert !is_cat2(.int)
	assert !is_cat2(.reference)
}

fn test_jint_truncation() {
	assert jint(0x1_0000_0001) == 1
	assert jint(-0x8000_0000) == -0x8000_0000
	// MIN_VALUE / -1 wraps
	assert jint(-2147483648 / -1) == -2147483648
	assert jchar(0x1_0041) == 0x41
	assert jbyte(0xFF) == -1
	assert jshort(0xFFFF) == -1
}

fn test_method_descriptors() {
	d := parse_method_descriptor('(IJ[Ljava/lang/String;)V')!
	assert d.args.len == 3
	assert d.args[0] == 'I'
	assert d.args[1] == 'J'
	assert d.args[2] == '[Ljava/lang/String;'
	assert d.arg_kinds[0] == .int
	assert d.arg_kinds[1] == .long
	assert d.arg_kinds[2] == .reference
	assert d.ret == 'V'
	assert d.ret_kind == .void

	d2 := parse_method_descriptor('(Ljava/lang/Object;)Ljava/lang/String;')!
	assert d2.args.len == 1
	assert d2.ret == 'Ljava/lang/String;'
	assert d2.ret_kind == .reference

	// array return types
	d3 := parse_method_descriptor('(Ljava/lang/String;)[Ljava/lang/String;')!
	assert d3.ret == '[Ljava/lang/String;'
	assert d3.ret_kind == .reference

	// primitives in return
	d4 := parse_method_descriptor('()I')!
	assert d4.ret == 'I'
	assert d4.ret_kind == .int

	d5 := parse_method_descriptor('()D')!
	assert d5.ret_kind == .double
}

fn test_field_descriptor_kinds() {
	assert field_descriptor_kind('I')! == .int
	assert field_descriptor_kind('J')! == .long
	assert field_descriptor_kind('Ljava/lang/String;')! == .reference
	assert field_descriptor_kind('[I')! == .reference
	assert array_element_descriptor('[I')! == 'I'
	assert array_element_descriptor('[[Ljava/lang/String;')! == '[Ljava/lang/String;'
	assert descriptor_internal_name('Ljava/lang/String;') == 'java/lang/String'
}

fn test_vmerror_iformats() {
	e := new_error(.runtime, 'boom')
	assert e.msg() == 'runtime: boom'
	assert e.code() == 0
	e2 := VmError{ kind: .linkage, message: 'x', class: 'A', method: 'm', offset: 3 }
	assert e2.msg().contains('[A.m]')
	assert e2.msg().contains('offset 3')
}

fn test_zero_values() {
	assert zero_value(.int).i == 0
	assert zero_value(.double).f == 0.0
	assert zero_value(.long).kind == .long
}
