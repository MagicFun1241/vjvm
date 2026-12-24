module jdk

import vjvm.core

// String / StringBuilder / StringBuffer natives. Java strings live as []u16
// (UTF-16 code units) on the heap; results that are new String objects are
// allocated uninterned (only CP constants and String.intern are interned).

pub fn register_string(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/String'
		super_c: 'java/lang/Object'
		ifaces:  ['java/lang/CharSequence', 'java/lang/Comparable', 'java/io/Serializable']
		fields:  [core.jdk_field('value', '[C')]
	)
	register_string_valueof(mut vm)
	register_string_natives(mut vm)
	register_stringbuilder_natives(mut vm)
	register_string_format(mut vm)
	register_string_fillins(mut vm)
}

// --------------------------------------------------------------------------
// String/StringBuilder fill-ins for framework compatibility
// --------------------------------------------------------------------------

fn register_string_fillins(mut vm core.Vm) {
	// ---- String ----
	vm.register_native('java/lang/String', 'codePoints', '()Ljava/util/stream/IntStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			units := vm.string_units(ctx.receiver)!
			mut items := []core.JavaValue{}
			for u in units {
				items << core.int_value_i64(i64(u))
			}
			mut d := core.StreamData{ kind: .int_, src: .list, list: items }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native('java/lang/String', 'chars', '()Ljava/util/stream/IntStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			units := vm.string_units(ctx.receiver)!
			mut items := []core.JavaValue{}
			for u in units {
				items << core.int_value_i64(i64(u))
			}
			mut d := core.StreamData{ kind: .int_, src: .list, list: items }
			return stream_alloc(mut vm, d)!
		})
	vm.register_native('java/lang/String', 'subSequence', '(II)Ljava/lang/CharSequence;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			units := vm.string_units(ctx.receiver)!
			start := int(args[0].i)
			end := int(args[1].i)
			if start < 0 || end > units.len || start > end {
				return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'begin ${start}, end ${end}, length ${units.len}')
			}
			return vm.new_java_string(units[start..end])!
		})
	vm.register_native('java/lang/String', 'stripLeading', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			units := vm.string_units(ctx.receiver)!
			mut i := 0
			for i < units.len && java_trim_char(units[i]) {
				i++
			}
			return vm.new_java_string(units[i..])!
		})
	vm.register_native('java/lang/String', 'stripTrailing', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			units := vm.string_units(ctx.receiver)!
			mut e := units.len
			for e > 0 && java_trim_char(units[e - 1]) {
				e--
			}
			return vm.new_java_string(units[..e])!
		})
	vm.register_native('java/lang/String', 'regionMatches', '(ZILjava/lang/String;II)Z',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			a := vm.string_units(ctx.receiver)!
			b := vm.string_units(args[2].ref)!
			ignore := args[0].i != 0
			toff := int(args[1].i)
			ooff := int(args[3].i)
			ln := int(args[4].i)
			if toff < 0 || ooff < 0 || toff + ln > a.len || ooff + ln > b.len {
				return core.bool_value(ln == 0)
			}
			for i := 0; i < ln; i++ {
				ca := a[toff + i]
				cb := b[ooff + i]
				if !ignore {
					if ca != cb {
						return core.bool_value(false)
					}
					continue
				}
				lca := if ca >= u16(`A`) && ca <= u16(`Z`) { ca + 32 } else { ca }
				lcb := if cb >= u16(`A`) && cb <= u16(`Z`) { cb + 32 } else { cb }
				if ca != cb && lca != lcb {
					return core.bool_value(false)
				}
			}
			return core.bool_value(true)
		})
	vm.register_native('java/lang/String', 'regionMatches', '(ILjava/lang/String;II)Z',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			a := vm.string_units(ctx.receiver)!
			b := vm.string_units(args[1].ref)!
			toff := int(args[0].i)
			ooff := int(args[2].i)
			ln := int(args[3].i)
			if toff < 0 || ooff < 0 || toff + ln > a.len || ooff + ln > b.len {
				return core.bool_value(ln == 0)
			}
			for i := 0; i < ln; i++ {
				if a[toff + i] != b[ooff + i] {
					return core.bool_value(false)
				}
			}
			return core.bool_value(true)
		})
	vm.register_native('java/lang/String', 'join', '(Ljava/lang/CharSequence;[Ljava/lang/CharSequence;)Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			delim := vm.string_units(args[0].ref)!
			mut out := []u16{}
			if core.is_null(args[1]) {
				return vm.new_java_string(out)!
			}
			elems := vm.heap(args[1].ref)!
			for i, e in elems.arr {
				if i > 0 {
					out << delim
				}
				if !core.is_null(e) {
					eo := vm.heap(e.ref)!
					if eo.kind == .string {
						out << eo.units
					} else {
						out << core.string_to_units(vm.java_tostring_value(e.ref, mut ctx.thread)!)
					}
				}
			}
			return vm.new_java_string(out)!
		})
		// String(byte[]) / String(byte[],int,int): decode UTF-8 (default charset)
	vm.register_native('java/lang/String', '<init>', '([B)V',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			ao := vm.heap(args[0].ref) or { return err }
			mut bytes := []u8{}
			for e in ao.arr {
				bytes << u8(e.i)
			}
			mut o := vm.heap(ctx.receiver) or { return err }
			o.kind = .string
			o.units = core.string_to_units(bytes.bytestr())
			return core.void_value()
		})
	vm.register_native('java/lang/String', '<init>', '([BII)V',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			ao := vm.heap(args[0].ref) or { return err }
			off := int(args[1].i)
			ln := int(args[2].i)
			mut bytes := []u8{}
			for i := 0; i < ln; i++ {
				bytes << u8(ao.arr[off + i].i)
			}
			mut o := vm.heap(ctx.receiver) or { return err }
			o.kind = .string
			o.units = core.string_to_units(bytes.bytestr())
			return core.void_value()
		})
vm.register_native('java/lang/String', 'getBytes', '(Ljava/lang/String;)[B',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			// minimal: MUTF-8 bytes regardless of the requested charset name
			s := core.units_to_string(vm.string_units(ctx.receiver)!)
			return java_string_get_bytes(mut vm, s)!
		})
	// ---- StringBuilder / StringBuffer ----
	for cls in ['java/lang/StringBuilder', 'java/lang/StringBuffer'] {
		c := cls
		vm.register_native(c, 'setCharAt', '(IC)V',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				i := int(args[0].i)
				if i < 0 || i >= o.units.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'index ${i}, length ${o.units.len}')
				}
				o.units[i] = u16(args[1].i)
				return core.void_value()
			})
		vm.register_native(c, 'deleteCharAt', '(I)Ljava/lang/StringBuilder;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				i := int(args[0].i)
				if i < 0 || i >= o.units.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'index ${i}, length ${o.units.len}')
				}
				o.units.delete(i)
				return core.reference_value(ctx.receiver)
			})
		vm.register_native(c, 'delete', '(II)Ljava/lang/StringBuilder;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				start := int(args[0].i)
				end := int(args[1].i)
				ln := o.units.len
				if start < 0 || start > end || end > ln {
					return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'start ${start}, end ${end}, length ${ln}')
				}
				if start == end {
					return core.reference_value(ctx.receiver)
				}
				o.units.delete_many(start, end - start)
				return core.reference_value(ctx.receiver)
			})
		vm.register_native(c, 'replace', '(IILjava/lang/String;)Ljava/lang/StringBuilder;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				start := int(args[0].i)
				end := int(args[1].i)
				ln := o.units.len
				if start < 0 || start > end || end > ln {
					return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'start ${start}, end ${end}, length ${ln}')
				}
				repl := vm.string_units(args[2].ref)!
				mut nu := []u16{}
				nu << o.units[..start]
				nu << repl
				nu << o.units[end..]
				o.units = nu
				return core.reference_value(ctx.receiver)
			})
		vm.register_native(c, 'indexOf', '(Ljava/lang/String;)I',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				pat := vm.string_units(args[0].ref)!
				return core.int_value(index_units(o.units, pat, 0))
			})
		vm.register_native(c, 'indexOf', '(Ljava/lang/String;I)I',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				pat := vm.string_units(args[0].ref)!
				return core.int_value(index_units(o.units, pat, int(args[1].i)))
			})
		vm.register_native(c, 'lastIndexOf', '(Ljava/lang/String;)I',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				pat := vm.string_units(args[0].ref)!
				mut i := o.units.len - pat.len
				for i >= 0 {
					if units_match(o.units, pat, i) {
						return core.int_value(i)
					}
					i--
				}
				return core.int_value(-1)
			})
	}
}

fn register_string_valueof(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/String'
		methods: [
			core.jdk_method('valueOf', '(I)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return vm.new_java_string(core.string_to_units(args[0].i.str()))!
			}),
			core.jdk_method('valueOf', '(J)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return vm.new_java_string(core.string_to_units(args[0].i.str()))!
			}),
			core.jdk_method('valueOf', '(C)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return vm.new_java_string([]u16{len: 1, init: u16(args[0].i)})!
			}),
			core.jdk_method('valueOf', '(Z)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return vm.new_java_string(core.string_to_units(if args[0].i != 0 {
					'true'
				} else {
					'false'
				}))!
			}),
			core.jdk_method('valueOf', '(F)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return vm.new_java_string(core.string_to_units(core.java_float_str(f32(args[0].f))))!
			}),
			core.jdk_method('valueOf', '(D)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return vm.new_java_string(core.string_to_units(core.java_double_str(args[0].f)))!
			}),
			core.jdk_method('valueOf', '([C)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				o := vm.heap(args[0].ref)!
				return vm.new_java_string(u16s_of_chars(o.arr))!
			}),
			core.jdk_method('valueOf', '(Ljava/lang/Object;)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return vm.new_java_string(core.string_to_units('null'))!
				}
				o := vm.heap(args[0].ref)!
				if o.kind == .string {
					return args[0]
				}
				s := vm.java_tostring_value(args[0].ref, mut ctx.thread)!
				return vm.new_java_string(core.string_to_units(s))!
			}),
		]
	)
}

fn u16s_of_chars(arr []core.JavaValue) []u16 {
	mut units := []u16{len: arr.len}
	for i, v in arr {
		units[i] = u16(v.i)
	}
	return units
}

fn register_string_natives(mut vm core.Vm) {
	// constructors
	// basics
	// search
	// new strings
	vm.register_jdk_class(
		name:    'java/lang/String'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.units = []u16{}
				return core.void_value()
			}),
			core.jdk_method('<init>', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				if !core.is_null(args[0]) {
					o.units = vm.string_units(args[0].ref)!
				}
				return core.void_value()
			}),
			core.jdk_method('<init>', '([C)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				mut ao := vm.heap(args[0].ref)!
				o.units = u16s_of_chars(ao.arr)
				return core.void_value()
			}),
			core.jdk_method('length', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(vm.string_units(ctx.receiver)!.len)
			}),
			core.jdk_method('isEmpty', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(vm.string_units(ctx.receiver)!.len == 0)
			}),
			core.jdk_method('charAt', '(I)C', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				i := int(args[0].i)
				if i < 0 || i >= units.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'index ${i}, length ${units.len}')
				}
				return core.char_value(units[i])
			}),
			core.jdk_method('hashCode', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.java_string_hash(vm.string_units(ctx.receiver)!))
			}),
			core.jdk_method('equals', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				o := vm.heap(args[0].ref)!
				if o.kind != .string {
					return core.bool_value(false)
				}
				a := vm.string_units(ctx.receiver)!
				return core.bool_value(core.units_key(a) == core.units_key(o.units))
			}),
			core.jdk_method('equalsIgnoreCase', '(Ljava/lang/String;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				return core.bool_value(core.units_to_string(a).to_lower() == core.units_to_string(b).to_lower())
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.reference_value(ctx.receiver)
			}),
			core.jdk_method('intern', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.reference_value(vm.intern_units(vm.string_units(ctx.receiver)!)!)
			}),
			core.jdk_method('compareTo', '(Ljava/lang/String;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				n := if a.len < b.len { a.len } else { b.len }
				for i := 0; i < n; i++ {
					if a[i] != b[i] {
						return core.int_value_i64(core.jint(i64(a[i]) - i64(b[i])))
					}
				}
				return core.int_value_i64(core.jint(i64(a.len) - i64(b.len)))
			}),
			core.jdk_method('compareTo', '(Ljava/lang/Object;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				n := if a.len < b.len { a.len } else { b.len }
				for i := 0; i < n; i++ {
					if a[i] != b[i] {
						return core.int_value_i64(core.jint(i64(a[i]) - i64(b[i])))
					}
				}
				return core.int_value_i64(core.jint(i64(a.len) - i64(b.len)))
			}),
			core.jdk_method('compareToIgnoreCase', '(Ljava/lang/String;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				n := if a.len < b.len { a.len } else { b.len }
				for i := 0; i < n; i++ {
					ca := if a[i] >= `A` && a[i] <= `Z` { a[i] + 32 } else { a[i] }
					cb := if b[i] >= `A` && b[i] <= `Z` { b[i] + 32 } else { b[i] }
					if ca != cb {
						return core.int_value_i64(core.jint(i64(ca) - i64(cb)))
					}
				}
				return core.int_value_i64(core.jint(i64(a.len) - i64(b.len)))
			}),
			core.jdk_method('indexOf', '(I)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				return core.int_value(index_u16_from(units, u16(args[0].i), 0))
			}),
			core.jdk_method('indexOf', '(II)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				mut from := int(args[1].i)
				if from < 0 {
					from = 0
				}
				if from >= units.len {
					return core.int_value(-1)
				}
				return core.int_value(index_u16_from(units, u16(args[0].i), from))
			}),
			core.jdk_method('lastIndexOf', '(I)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				for i := units.len - 1; i >= 0; i-- {
					if units[i] == u16(args[0].i) {
						return core.int_value(i)
					}
				}
				return core.int_value(-1)
			}),
			core.jdk_method('indexOf', '(Ljava/lang/String;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				return core.int_value(index_units(a, b, 0))
			}),
			core.jdk_method('indexOf', '(Ljava/lang/String;I)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				return core.int_value(index_units(a, b, int(args[1].i)))
			}),
			core.jdk_method('lastIndexOf', '(Ljava/lang/String;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				if b.len == 0 {
					return core.int_value(a.len)
				}
				for i := a.len - b.len; i >= 0; i-- {
					if units_match(a, b, i) {
						return core.int_value(i)
					}
				}
				return core.int_value(-1)
			}),
			core.jdk_method('contains', '(Ljava/lang/CharSequence;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				return core.bool_value(index_units(a, b, 0) >= 0)
			}),
			core.jdk_method('startsWith', '(Ljava/lang/String;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				return core.bool_value(a.len >= b.len && units_match(a, b, 0))
			}),
			core.jdk_method('startsWith', '(Ljava/lang/String;I)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				return core.bool_value(int(args[1].i) + b.len <= a.len && units_match(a, b, int(args[1].i)))
			}),
			core.jdk_method('endsWith', '(Ljava/lang/String;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				return core.bool_value(a.len >= b.len && units_match(a, b, a.len - b.len))
			}),
			core.jdk_method('substring', '(I)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				b := int(args[0].i)
				if b < 0 || b > units.len {
					return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'begin ${b}, length ${units.len}')
				}
				return vm.new_java_string(units[b..].clone())!
			}),
			core.jdk_method('substring', '(II)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				b := int(args[0].i)
				e := int(args[1].i)
				if b < 0 || e > units.len || b > e {
					return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'begin ${b}, end ${e}, length ${units.len}')
				}
				return vm.new_java_string(units[b..e].clone())!
			}),
			core.jdk_method('concat', '(Ljava/lang/String;)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				mut au := a.clone()
				au << ...b
				return vm.new_java_string(au)!
			}),
			core.jdk_method('repeat', '(I)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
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
			}),
			core.jdk_method('trim', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				return vm.new_java_string(trim_units(units, java_trim_char))!
			}),
			core.jdk_method('strip', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				return vm.new_java_string(trim_units(units, java_trim_char))!
			}),
			core.jdk_method('isBlank', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				for u in units {
					if u != u16(` `) && u != u16(`\t`) && u != u16(`\n`) && u != u16(`\r`) {
						return core.bool_value(false)
					}
				}
				return core.bool_value(true)
			}),
			core.jdk_method('replace', '(CC)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				old := u16(args[0].i)
				new := u16(args[1].i)
				mut out := []u16{cap: units.len}
				for u in units {
					out << if u == old { new } else { u }
				}
				return vm.new_java_string(out)!
			}),
			core.jdk_method('replace', '(Ljava/lang/CharSequence;Ljava/lang/CharSequence;)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				a := vm.string_units(ctx.receiver)!
				b := vm.string_units(args[0].ref)!
				c := vm.string_units(args[1].ref)!
				return vm.new_java_string(replace_units(a, b, c))!
			}),
			core.jdk_method('toUpperCase', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				s := core.units_to_string(units).to_upper()
				return vm.new_java_string(core.string_to_units(s))!
			}),
			core.jdk_method('toLowerCase', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				s := core.units_to_string(units).to_lower()
				return vm.new_java_string(core.string_to_units(s))!
			}),
			core.jdk_method('toCharArray', '()[C', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				arr := vm.alloc_array(.char, 'C', units.len)!
				mut ao := vm.heap(arr)!
				for i, u in units {
					ao.arr[i] = core.char_value(u)
				}
				return core.reference_value(arr)
			}),
			core.jdk_method('split', '(Ljava/lang/String;)[Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				regex := vm.string_of_ref(args[0].ref)!
				return java_string_split(mut vm, mut ctx.thread, units, regex, 0)!
			}),
			core.jdk_method('split', '(Ljava/lang/String;I)[Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				units := vm.string_units(ctx.receiver)!
				regex := vm.string_of_ref(args[0].ref)!
				return java_string_split(mut vm, mut ctx.thread, units, regex, int(args[1].i))!
			}),
			core.jdk_method('matches', '(Ljava/lang/String;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := core.units_to_string(vm.string_units(ctx.receiver)!)
				regex := vm.string_of_ref(args[0].ref)!
				return core.bool_value(re_fullmatch_string(mut vm, mut ctx.thread, s, regex)!)
			}),
			core.jdk_method('replaceAll', '(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := core.units_to_string(vm.string_units(ctx.receiver)!)
				regex := vm.string_of_ref(args[0].ref)!
				repl := vm.string_of_ref(args[1].ref)!
				return vm.new_java_string(core.string_to_units(re_replace_string(mut vm, mut ctx.thread, s, regex, repl, 0)!))!
			}),
			core.jdk_method('replaceFirst', '(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := core.units_to_string(vm.string_units(ctx.receiver)!)
				regex := vm.string_of_ref(args[0].ref)!
				repl := vm.string_of_ref(args[1].ref)!
				return vm.new_java_string(core.string_to_units(re_replace_string(mut vm, mut ctx.thread, s, regex, repl, 1)!))!
			}),
			core.jdk_method('getBytes', '()[B', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				s := core.units_to_string(vm.string_units(ctx.receiver)!)
				return java_string_get_bytes(mut vm, s)!
			}),
			core.jdk_method('chars', '()Ljava/util/stream/IntStream;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.VmError{ kind: .unsupported, message: 'String.chars() streams are not supported', offset: -1 }
			}),
		]
	)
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

// java_string_split routes through the core regex engine (regex.v).
fn java_string_split(mut vm core.Vm, mut ts &core.ThreadState, units []u16, regex string, limit int) !core.JavaValue {
	parts := re_split_string(mut vm, mut ts, units, regex, limit)!
	arr := vm.alloc_array(.reference, 'Ljava/lang/String;', parts.len)!
	mut ao := vm.heap(arr)!
	for i, p in parts {
		ao.arr[i] = core.reference_value(vm.alloc_string_uninterned(p)!)
	}
	return core.reference_value(arr)
}

// --------------------------------------------------------------------------
// StringBuilder / StringBuffer
// --------------------------------------------------------------------------

fn register_stringbuilder_natives(mut vm core.Vm) {
	for cls in ['java/lang/StringBuilder', 'java/lang/StringBuffer'] {
		c := cls
		vm.register_native(c, '<init>', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			o.units = []u16{}
			return core.void_value()
		})
		vm.register_native(c, '<init>', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			o.units = []u16{}
			return core.void_value()
		})
		vm.register_native(c, '<init>', '(Ljava/lang/String;)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			if !core.is_null(args[0]) {
				o.units = vm.string_units(args[0].ref)!.clone()
			} else {
				o.units = []u16{}
			}
			return core.void_value()
		})
		vm.register_native(c, 'length', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return core.int_value(vm.units_of(ctx.receiver)!.len)
		})
		vm.register_native(c, 'charAt', '(I)C', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			units := vm.units_of(ctx.receiver)!
			i := int(args[0].i)
			if i < 0 || i >= units.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'index ${i}, length ${units.len}')
			}
			return core.char_value(units[i])
		})
		vm.register_native(c, 'toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return vm.new_java_string(vm.units_of(ctx.receiver)!.clone())!
		})
		vm.register_native(c, 'reverse', '()Ljava/lang/StringBuilder;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			o.units = o.units.reverse()
			return core.reference_value(ctx.receiver)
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
			vm.register_native(c, 'append', dd, fn [dd] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				units := sb_append_units(vm, ctx, args[0], dd)!
				o.units << ...units
				return core.reference_value(ctx.receiver)
			})
		}
		vm.register_native(c, 'deleteCharAt', '(I)Ljava/lang/StringBuilder;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			i := int(args[0].i)
			if i < 0 || i >= o.units.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/StringIndexOutOfBoundsException', 'index ${i}, length ${o.units.len}')
			}
			o.units.delete(i)
			return core.reference_value(ctx.receiver)
		})
		vm.register_native(c, 'insert', '(ILjava/lang/String;)Ljava/lang/StringBuilder;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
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
			return core.reference_value(ctx.receiver)
		})
		vm.register_native(c, 'setLength', '(I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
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
			return core.void_value()
		})
		// StringBuffer same return types with StringBuffer class names
		_ = c
	}
}

fn sb_append_units(vm &core.Vm, ctx &core.NativeContext, v core.JavaValue, desc string) ![]u16 {
	sig := desc[1..desc.index(')') or { 1 }]
	match sig {
		'Z' { return core.string_to_units(if v.i != 0 { 'true' } else { 'false' }) }
		'C' { return []u16{len: 1, init: u16(v.i)} }
		'I', 'J' { return core.string_to_units(v.i.str()) }
		'F' { return core.string_to_units(core.java_float_str(f32(v.f))) }
		'D' { return core.string_to_units(core.java_double_str(v.f)) }
		'[C' {
			o := vm.heap(v.ref)!
			return u16s_of_chars(o.arr)
		}
		else {
			// Ljava/lang/String; or Object
			if core.is_null(v) {
				return core.string_to_units('null')
			}
			o := vm.heap(v.ref)!
			if o.kind == .string {
				return o.units
			}
			s := vm.java_tostring_value(v.ref, mut ctx.thread)!
			return core.string_to_units(s)
		}
	}
}

// --------------------------------------------------------------------------
// String.format / regex bridge (regex.pcre based, with documented gaps)
// --------------------------------------------------------------------------

fn register_string_format(mut vm core.Vm) {
	// Locale overloads accept and ignore the locale (formatting is
	// Locale.ROOT-style: '.' decimal separator)
	locale_descs := [
		'(Ljava/util/Locale;Ljava/lang/String;[Ljava/lang/Object;)Ljava/lang/String;',
	]
	for d in locale_descs {
		vm.register_native('java/lang/String', 'format', d, fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			fmt_s := vm.string_of_ref(args[1].ref)!
			oarr := vm.heap(args[2].ref)!
			mut jargs := []core.JavaValue{}
			for v in oarr.arr {
				jargs << v
			}
			conv := fn (mut vm core.Vm, mut ts &core.ThreadState, v core.JavaValue) !string {
				if core.is_null(v) {
					return 'null'
				}
				o := vm.heap(v.ref)!
				if o.kind == .string {
					return core.units_to_string(o.units)
				}
				return vm.java_tostring_value(v.ref, mut ts)!
			}
			mut ts := ctx.thread
			s := core.java_format(fmt_s, jargs, conv, mut vm, mut ts) or { return err }
			return vm.new_java_string(core.string_to_units(s))!
		})
	}
	vm.register_jdk_class(
		name:    'java/lang/String'
		methods: [
			core.jdk_method('format', '(Ljava/lang/String;[Ljava/lang/Object;)Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				fmt_s := vm.string_of_ref(args[0].ref)!
				oarr := vm.heap(args[1].ref)!
				mut jargs := []core.JavaValue{}
				for v in oarr.arr {
					jargs << v
				}
				conv := fn (mut vm core.Vm, mut ts &core.ThreadState, v core.JavaValue) !string {
					if core.is_null(v) {
						return 'null'
					}
					o := vm.heap(v.ref)!
					if o.kind == .string {
						return core.units_to_string(o.units)
					}
					return vm.java_tostring_value(v.ref, mut ts)!
				}
				mut ts := ctx.thread
				s := core.java_format(fmt_s, jargs, conv, mut vm, mut ts) or { return err }
				return vm.new_java_string(core.string_to_units(s))!
			}),
		]
	)
}

fn java_string_get_bytes(mut vm core.Vm, s string) !core.JavaValue {
	// ASCII fast path for common cases; UTF-8 bytes otherwise
	arr := vm.alloc_array(.byte, 'B', s.len)!
	mut ao := vm.heap(arr)!
	for i, b in s.bytes() {
		ao.arr[i] = core.int_value_i64(i64(i8(b)))
	}
	return core.reference_value(arr)
}
