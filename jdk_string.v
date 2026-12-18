module vjvm

// String / StringBuilder / StringBuffer natives. Java strings live as []u16
// (UTF-16 code units) on the heap; results that are new String objects are
// allocated uninterned (only CP constants and String.intern are interned).

fn (mut vm Vm) new_java_string(units []u16) !JavaValue {
	return reference_value(vm.alloc_string_uninterned(units)!)
}

fn (mut vm Vm) string_arg(v JavaValue) !string {
	if is_null(v) {
		return 'null'
	}
	return vm.string_of_ref(v.ref)
}

// java_string_hash implements String.hashCode (s[0]*31^(n-1) + ...).
fn java_string_hash(units []u16) i64 {
	mut h := i64(0)
	for u in units {
		h = jint(31 * h + i64(u))
	}
	return h
}

// register_builtins_string registers String/StringBuilder natives.
pub fn (mut vm Vm) register_builtins_string() ! {
	vm.register_string_natives()
	vm.register_stringbuilder_natives()
	vm.register_string_valueof()
	vm.register_string_format()
}

fn (mut vm Vm) register_string_valueof() {
	vm.reg('java/lang/String', 'valueOf', '(I)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return vm.new_java_string(string_to_units(args[0].i.str()))!
	})
	vm.reg('java/lang/String', 'valueOf', '(J)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return vm.new_java_string(string_to_units(args[0].i.str()))!
	})
	vm.reg('java/lang/String', 'valueOf', '(C)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return vm.new_java_string([]u16{len: 1, init: u16(args[0].i)})!
	})
	vm.reg('java/lang/String', 'valueOf', '(Z)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return vm.new_java_string(string_to_units(if args[0].i != 0 { 'true' } else { 'false' }))!
	})
	vm.reg('java/lang/String', 'valueOf', '(F)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return vm.new_java_string(string_to_units(java_float_str(f32(args[0].f))))!
	})
	vm.reg('java/lang/String', 'valueOf', '(D)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return vm.new_java_string(string_to_units(java_double_str(args[0].f)))!
	})
	vm.reg('java/lang/String', 'valueOf', '([C)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		o := vm.heap(args[0].ref)!
		return vm.new_java_string(u16s_of_chars(o.arr))!
	})
	vm.reg('java/lang/String', 'valueOf', '(Ljava/lang/Object;)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			return vm.new_java_string(string_to_units('null'))!
		}
		o := vm.heap(args[0].ref)!
		if o.kind == .string {
			return args[0]
		}
		s := vm.java_tostring_value(args[0].ref, mut ctx.thread)!
		return vm.new_java_string(string_to_units(s))!
	})
}

fn u16s_of_chars(arr []JavaValue) []u16 {
	mut units := []u16{len: arr.len}
	for i, v in arr {
		units[i] = u16(v.i)
	}
	return units
}

fn (mut vm Vm) register_string_natives() {
	// constructors
	vm.reg('java/lang/String', '<init>', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		o.units = []u16{}
		return void_value()
	})
	vm.reg('java/lang/String', '<init>', '(Ljava/lang/String;)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		if !is_null(args[0]) {
			o.units = vm.string_units(args[0].ref)!
		}
		return void_value()
	})
	vm.reg('java/lang/String', '<init>', '([C)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		mut ao := vm.heap(args[0].ref)!
		o.units = u16s_of_chars(ao.arr)
		return void_value()
	})
	// basics
	vm.reg('java/lang/String', 'length', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return int_value(vm.string_units(ctx.receiver)!.len)
	})
	vm.reg('java/lang/String', 'isEmpty', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return bool_value(vm.string_units(ctx.receiver)!.len == 0)
	})
	vm.reg('java/lang/String', 'charAt', '(I)C', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		i := int(args[0].i)
		if i < 0 || i >= units.len {
			return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'index ${i}, length ${units.len}')
		}
		return char_value(units[i])
	})
	vm.reg('java/lang/String', 'hashCode', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return int_value_i64(java_string_hash(vm.string_units(ctx.receiver)!))
	})
	vm.reg('java/lang/String', 'equals', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			return bool_value(false)
		}
		o := vm.heap(args[0].ref)!
		if o.kind != .string {
			return bool_value(false)
		}
		a := vm.string_units(ctx.receiver)!
		return bool_value(units_key(a) == units_key(o.units))
	})
	vm.reg('java/lang/String', 'equalsIgnoreCase', '(Ljava/lang/String;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			return bool_value(false)
		}
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		return bool_value(units_to_string(a).to_lower() == units_to_string(b).to_lower())
	})
	vm.reg('java/lang/String', 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return reference_value(ctx.receiver)
	})
	vm.reg('java/lang/String', 'intern', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return reference_value(vm.intern_units(vm.string_units(ctx.receiver)!)!)
	})
	vm.reg('java/lang/String', 'compareTo', '(Ljava/lang/String;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		n := if a.len < b.len { a.len } else { b.len }
		for i := 0; i < n; i++ {
			if a[i] != b[i] {
				return int_value_i64(jint(i64(a[i]) - i64(b[i])))
			}
		}
		return int_value_i64(jint(i64(a.len) - i64(b.len)))
	})
	vm.reg('java/lang/String', 'compareTo', '(Ljava/lang/Object;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		n := if a.len < b.len { a.len } else { b.len }
		for i := 0; i < n; i++ {
			if a[i] != b[i] {
				return int_value_i64(jint(i64(a[i]) - i64(b[i])))
			}
		}
		return int_value_i64(jint(i64(a.len) - i64(b.len)))
	})
	vm.reg('java/lang/String', 'compareToIgnoreCase', '(Ljava/lang/String;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := units_to_string(vm.string_units(ctx.receiver)!).to_lower()
		b := units_to_string(vm.string_units(args[0].ref)!).to_lower()
		return int_value_i64(jint(i64(a.len) - i64(b.len)))
	})
	// search
	vm.reg('java/lang/String', 'indexOf', '(I)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		return int_value(index_u16_from(units, u16(args[0].i), 0))
	})
	vm.reg('java/lang/String', 'indexOf', '(II)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		mut from := int(args[1].i)
		if from < 0 {
			from = 0
		}
		if from >= units.len {
			return int_value(-1)
		}
		return int_value(index_u16_from(units, u16(args[0].i), from))
	})
	vm.reg('java/lang/String', 'lastIndexOf', '(I)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		for i := units.len - 1; i >= 0; i-- {
			if units[i] == u16(args[0].i) {
				return int_value(i)
			}
		}
		return int_value(-1)
	})
	vm.reg('java/lang/String', 'indexOf', '(Ljava/lang/String;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		return int_value(index_units(a, b, 0))
	})
	vm.reg('java/lang/String', 'indexOf', '(Ljava/lang/String;I)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		return int_value(index_units(a, b, int(args[1].i)))
	})
	vm.reg('java/lang/String', 'lastIndexOf', '(Ljava/lang/String;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		if b.len == 0 {
			return int_value(a.len)
		}
		for i := a.len - b.len; i >= 0; i-- {
			if units_match(a, b, i) {
				return int_value(i)
			}
		}
		return int_value(-1)
	})
	vm.reg('java/lang/String', 'contains', '(Ljava/lang/CharSequence;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		return bool_value(index_units(a, b, 0) >= 0)
	})
	vm.reg('java/lang/String', 'startsWith', '(Ljava/lang/String;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		return bool_value(a.len >= b.len && units_match(a, b, 0))
	})
	vm.reg('java/lang/String', 'startsWith', '(Ljava/lang/String;I)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		return bool_value(int(args[1].i) + b.len <= a.len && units_match(a, b, int(args[1].i)))
	})
	vm.reg('java/lang/String', 'endsWith', '(Ljava/lang/String;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		return bool_value(a.len >= b.len && units_match(a, b, a.len - b.len))
	})
	// new strings
	vm.reg('java/lang/String', 'substring', '(I)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		b := int(args[0].i)
		if b < 0 || b > units.len {
			return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'begin ${b}, length ${units.len}')
		}
		return vm.new_java_string(units[b..].clone())!
	})
	vm.reg('java/lang/String', 'substring', '(II)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		b := int(args[0].i)
		e := int(args[1].i)
		if b < 0 || e > units.len || b > e {
			return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'begin ${b}, end ${e}, length ${units.len}')
		}
		return vm.new_java_string(units[b..e].clone())!
	})
	vm.reg('java/lang/String', 'concat', '(Ljava/lang/String;)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		mut au := a.clone()
		au << ...b
		return vm.new_java_string(au)!
	})
	vm.reg('java/lang/String', 'repeat', '(I)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		n := int(args[0].i)
		if n < 0 {
			return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'count is negative: ${n}')
		}
		mut out := []u16{cap: units.len * n}
		for _ in 0 .. n {
			out << ...units
		}
		return vm.new_java_string(out)!
	})
	vm.reg('java/lang/String', 'trim', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		return vm.new_java_string(trim_units(units, java_trim_char))!
	})
	vm.reg('java/lang/String', 'strip', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		return vm.new_java_string(trim_units(units, java_trim_char))!
	})
	vm.reg('java/lang/String', 'isBlank', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		for u in units {
			if u != u16(` `) && u != u16(`\t`) && u != u16(`\n`) && u != u16(`\r`) {
				return bool_value(false)
			}
		}
		return bool_value(true)
	})
	vm.reg('java/lang/String', 'replace', '(CC)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		old := u16(args[0].i)
		new := u16(args[1].i)
		mut out := []u16{cap: units.len}
		for u in units {
			out << if u == old { new } else { u }
		}
		return vm.new_java_string(out)!
	})
	vm.reg('java/lang/String', 'replace', '(Ljava/lang/CharSequence;Ljava/lang/CharSequence;)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		a := vm.string_units(ctx.receiver)!
		b := vm.string_units(args[0].ref)!
		c := vm.string_units(args[1].ref)!
		return vm.new_java_string(replace_units(a, b, c))!
	})
	vm.reg('java/lang/String', 'toUpperCase', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		s := units_to_string(units).to_upper()
		return vm.new_java_string(string_to_units(s))!
	})
	vm.reg('java/lang/String', 'toLowerCase', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		s := units_to_string(units).to_lower()
		return vm.new_java_string(string_to_units(s))!
	})
	vm.reg('java/lang/String', 'toCharArray', '()[C', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		arr := vm.alloc_array(.char, 'C', units.len)!
		mut ao := vm.heap(arr)!
		for i, u in units {
			ao.arr[i] = char_value(u)
		}
		return reference_value(arr)
	})
	vm.reg('java/lang/String', 'split', '(Ljava/lang/String;)[Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		regex := vm.string_of_ref(args[0].ref)!
		return vm.java_string_split(units, regex, 0)!
	})
	vm.reg('java/lang/String', 'split', '(Ljava/lang/String;I)[Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		units := vm.string_units(ctx.receiver)!
		regex := vm.string_of_ref(args[0].ref)!
		return vm.java_string_split(units, regex, int(args[1].i))!
	})
	vm.reg('java/lang/String', 'matches', '(Ljava/lang/String;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := units_to_string(vm.string_units(ctx.receiver)!)
		regex := vm.string_of_ref(args[0].ref)!
		return bool_value(java_regex_fullmatch(s, regex))
	})
	vm.reg('java/lang/String', 'replaceAll', '(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := units_to_string(vm.string_units(ctx.receiver)!)
		regex := vm.string_of_ref(args[0].ref)!
		repl := vm.string_of_ref(args[1].ref)!
		return vm.new_java_string(string_to_units(java_regex_replace_all(s, regex, repl)))!
	})
	vm.reg('java/lang/String', 'replaceFirst', '(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := units_to_string(vm.string_units(ctx.receiver)!)
		regex := vm.string_of_ref(args[0].ref)!
		repl := vm.string_of_ref(args[1].ref)!
		return vm.new_java_string(string_to_units(java_regex_replace_first(s, regex, repl)))!
	})
	vm.reg('java/lang/String', 'getBytes', '()[B', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		s := units_to_string(vm.string_units(ctx.receiver)!)
		return vm.java_string_get_bytes(s)!
	})
	vm.reg('java/lang/String', 'chars', '()Ljava/util/stream/IntStream;', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return VmError{ kind: .unsupported, message: 'String.chars() streams are not supported', offset: -1 }
	})
}

fn index_u16_from(units []u16, target u16, from int) int {
	for i := from; i < units.len; i++ {
		if units[i] == target {
			return i
		}
	}
	return -1
}

fn index_units(a []u16, b []u16, from int) int {
	if b.len == 0 {
		return if from <= a.len { from } else { a.len }
	}
	if from < 0 {
		return -1
	}
	if b.len > a.len {
		return -1
	}
	for i := from; i <= a.len - b.len; i++ {
		if units_match(a, b, i) {
			return i
		}
	}
	return -1
}

fn units_match(a []u16, b []u16, at int) bool {
	if at + b.len > a.len {
		return false
	}
	for i := 0; i < b.len; i++ {
		if a[at + i] != b[i] {
			return false
		}
	}
	return true
}

fn java_trim_char(u u16) bool {
	return u <= u16(` `)
}

fn trim_units(units []u16, f fn (u16) bool) []u16 {
	mut start := 0
	mut end := units.len
	for start < end && f(units[start]) {
		start++
	}
	for end > start && f(units[end - 1]) {
		end--
	}
	return units[start..end].clone()
}

fn replace_units(a []u16, b []u16, c []u16) []u16 {
	if b.len == 0 {
		return a.clone()
	}
	mut out := []u16{}
	mut i := 0
	for i < a.len {
		if i + b.len <= a.len && units_match(a, b, i) {
			out << ...c
			i += b.len
		} else {
			out << a[i]
			i++
		}
	}
	return out
}

// java_string_split: literal fast path for plain strings, regex fallback.
fn (mut vm Vm) java_string_split(units []u16, regex string, limit int) !JavaValue {
	mut parts := [][]u16{}
	if is_simple_regex(regex) {
		sep := mutf8_decode(regex.bytes())
		if sep.len == 0 {
			return VmError{ kind: .runtime, message: 'empty split pattern', offset: -1 }
		}
		mut start := 0
		mut i := 0
		for i <= units.len - sep.len {
			if units_match(units, sep, i) {
				parts << units[start..i].clone()
				start = i + sep.len
				i = start
			} else {
				i++
			}
		}
		parts << units[start..].clone()
		// remove trailing empties when limit == 0
		if limit == 0 {
			for parts.len > 0 && parts[parts.len - 1].len == 0 {
				parts.delete(parts.len - 1)
			}
		} else if limit > 0 {
			// re-split respecting limit: keep at most limit-1 splits
			parts = split_limited(units, sep, limit)
		}
	} else {
		s := units_to_string(units)
		str_parts := java_regex_split(s, regex, limit)
		for p in str_parts {
			parts << string_to_units(p)
		}
	}
	arr := vm.alloc_array(.reference, 'Ljava/lang/String;', parts.len)!
	mut ao := vm.heap(arr)!
	for i, p in parts {
		ao.arr[i] = reference_value(vm.alloc_string_uninterned(p)!)
	}
	return reference_value(arr)
}

fn split_limited(units []u16, sep []u16, limit int) [][]u16 {
	mut parts := [][]u16{}
	mut start := 0
	mut i := 0
	for i <= units.len - sep.len && parts.len < limit - 1 {
		if units_match(units, sep, i) {
			parts << units[start..i].clone()
			start = i + sep.len
			i = start
		} else {
			i++
		}
	}
	parts << units[start..].clone()
	return parts
}

fn is_simple_regex(regex string) bool {
	if regex == '' {
		return false
	}
	for c in regex.bytes() {
		if c in [`\\`, `[`, `]`, `(`, `)`, `{`, `}`, `*`, `+`, `?`, `|`, `^`, `$`, `.`] {
			return false
		}
	}
	return true
}

// --------------------------------------------------------------------------
// StringBuilder / StringBuffer
// --------------------------------------------------------------------------

fn (mut vm Vm) register_stringbuilder_natives() {
	for cls in ['java/lang/StringBuilder', 'java/lang/StringBuffer'] {
		c := cls
		vm.reg(c, '<init>', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			mut o := vm.heap(ctx.receiver)!
			o.units = []u16{}
			return void_value()
		})
		vm.reg(c, '<init>', '(I)V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			mut o := vm.heap(ctx.receiver)!
			o.units = []u16{}
			return void_value()
		})
		vm.reg(c, '<init>', '(Ljava/lang/String;)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			mut o := vm.heap(ctx.receiver)!
			if !is_null(args[0]) {
				o.units = vm.string_units(args[0].ref)!.clone()
			} else {
				o.units = []u16{}
			}
			return void_value()
		})
		vm.reg(c, 'length', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			return int_value(vm.units_of(ctx.receiver)!.len)
		})
		vm.reg(c, 'charAt', '(I)C', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			units := vm.units_of(ctx.receiver)!
			i := int(args[0].i)
			if i < 0 || i >= units.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'index ${i}, length ${units.len}')
			}
			return char_value(units[i])
		})
		vm.reg(c, 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			return vm.new_java_string(vm.units_of(ctx.receiver)!.clone())!
		})
		vm.reg(c, 'reverse', '()Ljava/lang/StringBuilder;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			mut o := vm.heap(ctx.receiver)!
			o.units = o.units.reverse()
			return reference_value(ctx.receiver)
		})
		// append overloads
		appends := [
			'(Z)Ljava/lang/${cls[10..]};',
			'(C)Ljava/lang/${cls[10..]};',
			'(I)Ljava/lang/${cls[10..]};',
			'(J)Ljava/lang/${cls[10..]};',
			'(F)Ljava/lang/${cls[10..]};',
			'(D)Ljava/lang/${cls[10..]};',
			'(Ljava/lang/String;)Ljava/lang/${cls[10..]};',
			'(Ljava/lang/Object;)Ljava/lang/${cls[10..]};',
			'([C)Ljava/lang/${cls[10..]};',
		]
		for d in appends {
			dd := d
			vm.reg(c, 'append', dd, fn [dd] (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
				mut o := vm.heap(ctx.receiver)!
				units := sb_append_units(vm, ctx, args[0], dd)!
				o.units << ...units
				return reference_value(ctx.receiver)
			})
		}
		vm.reg(c, 'deleteCharAt', '(I)Ljava/lang/StringBuilder;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			mut o := vm.heap(ctx.receiver)!
			i := int(args[0].i)
			if i < 0 || i >= o.units.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'index ${i}, length ${o.units.len}')
			}
			o.units.delete(i)
			return reference_value(ctx.receiver)
		})
		vm.reg(c, 'insert', '(ILjava/lang/String;)Ljava/lang/StringBuilder;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			mut o := vm.heap(ctx.receiver)!
			at := int(args[0].i)
			if at < 0 || at > o.units.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'offset ${at}, length ${o.units.len}')
			}
			ins := vm.units_of(args[1].ref)!
			mut nu := []u16{cap: o.units.len + ins.len}
			nu << ...o.units[..at]
			nu << ...ins
			nu << ...o.units[at..]
			o.units = nu
			return reference_value(ctx.receiver)
		})
		vm.reg(c, 'setLength', '(I)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			mut o := vm.heap(ctx.receiver)!
			n := int(args[0].i)
			if n < 0 {
				return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'length ${n}')
			}
			if n <= o.units.len {
				o.units = o.units[..n].clone()
			} else {
				for o.units.len < n {
					o.units << u16(0)
				}
			}
			return void_value()
		})
		// StringBuffer same return types with StringBuffer class names
		_ = c
	}
}

fn sb_append_units(vm &Vm, ctx &NativeContext, v JavaValue, desc string) ![]u16 {
	sig := desc[1..desc.index(')') or { 1 }]
	match sig {
		'Z' { return string_to_units(if v.i != 0 { 'true' } else { 'false' }) }
		'C' { return []u16{len: 1, init: u16(v.i)} }
		'I', 'J' { return string_to_units(v.i.str()) }
		'F' { return string_to_units(java_float_str(f32(v.f))) }
		'D' { return string_to_units(java_double_str(v.f)) }
		'[C' {
			o := vm.heap(v.ref)!
			return u16s_of_chars(o.arr)
		}
		else {
			// Ljava/lang/String; or Object
			if is_null(v) {
				return string_to_units('null')
			}
			o := vm.heap(v.ref)!
			if o.kind == .string {
				return o.units
			}
			s := vm.java_tostring_value(v.ref, mut ctx.thread)!
			return string_to_units(s)
		}
	}
}

// --------------------------------------------------------------------------
// String.format / regex bridge (regex.pcre based, with documented gaps)
// --------------------------------------------------------------------------

fn (mut vm Vm) register_string_format() {
	// Locale overloads accept and ignore the locale (formatting is
	// Locale.ROOT-style: '.' decimal separator)
	locale_descs := [
		'(Ljava/util/Locale;Ljava/lang/String;[Ljava/lang/Object;)Ljava/lang/String;',
	]
	for d in locale_descs {
		vm.reg('java/lang/String', 'format', d, fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			fmt_s := vm.string_of_ref(args[1].ref)!
			oarr := vm.heap(args[2].ref)!
			mut jargs := []JavaValue{}
			for v in oarr.arr {
				jargs << v
			}
			conv := fn (mut vm Vm, mut ts &ThreadState, v JavaValue) !string {
				if is_null(v) {
					return 'null'
				}
				o := vm.heap(v.ref)!
				if o.kind == .string {
					return units_to_string(o.units)
				}
				return vm.java_tostring_value(v.ref, mut ts)!
			}
			mut ts := ctx.thread
			s := java_format(fmt_s, jargs, conv, mut vm, mut ts) or { return err }
			return vm.new_java_string(string_to_units(s))!
		})
	}
	vm.reg('java/lang/String', 'format', '(Ljava/lang/String;[Ljava/lang/Object;)Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		fmt_s := vm.string_of_ref(args[0].ref)!
		oarr := vm.heap(args[1].ref)!
		mut jargs := []JavaValue{}
		for v in oarr.arr {
			jargs << v
		}
		conv := fn (mut vm Vm, mut ts &ThreadState, v JavaValue) !string {
			if is_null(v) {
				return 'null'
			}
			o := vm.heap(v.ref)!
			if o.kind == .string {
				return units_to_string(o.units)
			}
			return vm.java_tostring_value(v.ref, mut ts)!
		}
		mut ts := ctx.thread
		s := java_format(fmt_s, jargs, conv, mut vm, mut ts) or { return err }
		return vm.new_java_string(string_to_units(s))!
	})
}

fn (mut vm Vm) java_string_get_bytes(s string) !JavaValue {
	// ASCII fast path for common cases; UTF-8 bytes otherwise
	arr := vm.alloc_array(.byte, 'B', s.len)!
	mut ao := vm.heap(arr)!
	for i, b in s.bytes() {
		ao.arr[i] = int_value_i64(i64(i8(b)))
	}
	return reference_value(arr)
}

// java_regex_* delegate to a tiny regex engine subset (see jdk_regex section
// in README): supports literal text and the most common operators.
fn java_regex_fullmatch(s string, regex string) bool {
	m := java_regex_compile(regex) or { return false }
	return java_regex_matches_whole(m, s)
}

fn java_regex_matches_whole(m []RegexNode, s string) bool {
	// try match at every start; require full consumption
	for start := 0; start <= s.len; start++ {
		if java_regex_match_len(m, s, start) == s.len {
			return true
		}
	}
	return false
}

fn java_regex_replace_all(s string, regex string, repl string) string {
	return java_regex_replace_n(s, regex, repl, -1)
}

fn java_regex_replace_first(s string, regex string, repl string) string {
	return java_regex_replace_n(s, regex, repl, 1)
}

fn java_regex_split(s string, regex string, limit int) []string {
	m := java_regex_compile(regex) or {
		return [s]
	}
	mut parts := []string{}
	mut start := 0
	mut i := 0
	for i <= s.len {
		end := java_regex_match_len(m, s, i)
		if end > i {
			parts << s[start..i]
			start = end
			i = end
			if limit > 0 && parts.len == limit - 1 {
				break
			}
		} else {
			i++
		}
	}
	parts << s[start..]
	if limit == 0 {
		for parts.len > 1 && parts[parts.len - 1] == '' {
			parts.delete(parts.len - 1)
		}
	}
	return parts
}

fn java_regex_replace_n(s string, regex string, repl string, maxn int) string {
	m := java_regex_compile(regex) or { return s }
	mut out := []u8{}
	mut start := 0
	mut i := 0
	mut count := 0
	for i <= s.len {
		end := java_regex_match_len(m, s, i)
		if end > i {
			out << ...s[start..i].bytes()
			out << ...repl.bytes()
			start = end
			i = end
			count++
			if maxn >= 0 && count >= maxn {
				break
			}
		} else {
			i++
		}
	}
	out << ...s[start..].bytes()
	return out.bytestr()
}

// --------------------------------------------------------------------------
// Minimal regex engine: atoms = literal chars, '.', classes [...], escapes
// \d \w \s; quantifiers *, +, ?, {n,m}; anchors ^ $. Grouping is not supported
// (documented limitation; regex.pcre is planned as replacement).
// --------------------------------------------------------------------------

struct RegexNode {
pub mut:
	atom  u8 // 0 = any, 1 = literal, 2 = class, 3 = digit, 4 = word, 5 = space
	ch    u8
	class []u8
	min   int
	max   int // -1 = unbounded
}

fn java_regex_compile(regex string) ![]RegexNode {
	mut nodes := []RegexNode{}
	b := regex.bytes()
	mut i := 0
	for i < b.len {
		c := b[i]
		mut atom := RegexNode{ min: 1, max: 1 }
		if c == `^` {
			i++
			nodes << RegexNode{ atom: 6, min: 0, max: 0 }
			continue
		}
		if c == `$` {
			i++
			nodes << RegexNode{ atom: 7, min: 0, max: 0 }
			continue
		}
		if c == `\\` {
			if i + 1 >= b.len {
				return error('trailing backslash')
			}
			i++
			e := b[i]
			atom.atom = match e {
				`d` { 3 }
				`w` { 4 }
				`s` { 5 }
				else { 1 }
			}
			atom.ch = e
			i++
		} else if c == `.` {
			atom.atom = 0
			i++
		} else if c == `[` {
			mut j := i + 1
			mut set := []u8{}
			mut neg := false
			if j < b.len && b[j] == `^` {
				neg = true
				j++
			}
			for j < b.len && b[j] != `]` {
				set << b[j]
				j++
			}
			if j >= b.len {
				return error('unterminated class')
			}
			atom.atom = 2
			atom.class = set
			atom.ch = if neg { u8(1) } else { u8(0) } // 1 = negated
			i = j + 1
		} else {
			atom.atom = 1
			atom.ch = c
			i++
		}
		// quantifier
		if i < b.len {
			q := b[i]
			if q == `*` {
				atom.min = 0
				atom.max = -1
				i++
			} else if q == `+` {
				atom.min = 1
				atom.max = -1
				i++
			} else if q == `?` {
				atom.min = 0
				atom.max = 1
				i++
			} else if q == `{` {
				mut j := i + 1
				mut min := 0
				mut max := 0
				mut have_max := false
				for j < b.len && b[j] >= `0` && b[j] <= `9` {
					min = min * 10 + int(b[j] - `0`)
					j++
				}
				max = min
				if j < b.len && b[j] == `,` {
					j++
					max = -1
					if j < b.len && b[j] >= `0` && b[j] <= `9` {
						max = 0
						for j < b.len && b[j] >= `0` && b[j] <= `9` {
							max = max * 10 + int(b[j] - `0`)
							j++
						}
					}
					have_max = true
				}
				if j >= b.len || b[j] != `}` || (!have_max && j >= b.len) {
					return error('bad quantifier')
				}
				atom.min = min
				atom.max = max
				i = j + 1
			}
		}
		nodes << atom
	}
	return nodes
}

fn regex_atom_match(n &RegexNode, c u8) bool {
	match n.atom {
		0 { return true }
		1 { return c == n.ch }
		2 {
			in_set := n.class.contains(c)
			return if n.ch == 1 { !in_set } else { in_set }
		}
		3 { return c >= `0` && c <= `9` }
		4 {
			return (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`) || c == `_`
		}
		5 { return c == ` ` || c == `\t` || c == `\n` || c == `\r` }
		else { return false }
	}
}

// java_regex_match_len tries to match all nodes starting at `start`, returns
// the end index of the longest match, or -1.
fn java_regex_match_len(nodes []RegexNode, s string, start int) int {
	sb := s.bytes()
	return regex_match_nodes(nodes, sb, start, 0)
}

fn regex_match_nodes(nodes []RegexNode, sb []u8, pos int, ni int) int {
	if ni >= nodes.len {
		return pos
	}
	n := &nodes[ni]
	// anchors
	if n.atom == 6 {
		if pos != 0 {
			return -1
		}
		return regex_match_nodes(nodes, sb, pos, ni + 1)
	}
	if n.atom == 7 {
		if pos != sb.len {
			return -1
		}
		return regex_match_nodes(nodes, sb, pos, ni + 1)
	}
	// greedy backtracking quantifier match
	mut count := 0
	mut p := pos
	for n.max < 0 || count < n.max {
		if p < sb.len && regex_atom_match(n, sb[p]) {
			p++
			count++
		} else {
			break
		}
	}
	for count >= n.min {
		r := regex_match_nodes(nodes, sb, p, ni + 1)
		if r >= 0 {
			return r
		}
		if count == 0 {
			break
		}
		p--
		count--
	}
	return -1
}
