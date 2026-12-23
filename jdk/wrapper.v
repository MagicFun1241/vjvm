module jdk

import math
import strconv
import math.bits as mbits
import vjvm.core

// java.lang wrapper classes: box/unbox, parse, compare, bitops.

struct WrapperShape {
	cls        string
	prim       string
	prim_name  string
	unbox      string
	value_desc string
}

// register_wrapper_shapes declares the 8 wrapper classes (value field,
// Comparable) and their static constant prefill; Boolean's TRUE/FALSE need
// heap allocation, so they register an init hook instead of statics.
fn register_wrapper_shapes(mut vm core.Vm) {
	specs := [
		WrapperShape{ cls: 'java/lang/Integer', prim: 'I', prim_name: 'int', unbox: 'intValue', value_desc: 'I' },
		WrapperShape{ cls: 'java/lang/Long', prim: 'J', prim_name: 'long', unbox: 'longValue', value_desc: 'J' },
		WrapperShape{ cls: 'java/lang/Short', prim: 'S', prim_name: 'short', unbox: 'shortValue', value_desc: 'S' },
		WrapperShape{ cls: 'java/lang/Byte', prim: 'B', prim_name: 'byte', unbox: 'byteValue', value_desc: 'B' },
		WrapperShape{ cls: 'java/lang/Float', prim: 'F', prim_name: 'float', unbox: 'floatValue', value_desc: 'F' },
		WrapperShape{ cls: 'java/lang/Double', prim: 'D', prim_name: 'double', unbox: 'doubleValue', value_desc: 'D' },
		WrapperShape{ cls: 'java/lang/Boolean', prim: 'Z', prim_name: 'boolean', unbox: 'booleanValue', value_desc: 'Z' },
		WrapperShape{ cls: 'java/lang/Character', prim: 'C', prim_name: 'char', unbox: 'charValue', value_desc: 'C' },
	]
	for s in specs {
		short_cls := s.cls[10..]
		box_desc := '(${s.prim})Ljava/lang/${short_cls};'
		_ = box_desc
		mut statics := map[string]core.JavaValue{}
		mut init_hook := ?core.InitHook(none)
		match s.cls {
			'java/lang/Integer' {
				statics = {
					'MAX_VALUE': core.int_value(2147483647)
					'MIN_VALUE': core.int_value(-2147483648)
				}
			}
			'java/lang/Long' {
				statics = {
					'MAX_VALUE': core.long_value(9223372036854775807)
					'MIN_VALUE': core.long_value(i64(-9223372036854775808))
				}
			}
			'java/lang/Short' {
				statics = {
					'MAX_VALUE': core.short_value(32767)
					'MIN_VALUE': core.short_value(-32768)
				}
			}
			'java/lang/Byte' {
				statics = {
					'MAX_VALUE': core.byte_value(127)
					'MIN_VALUE': core.byte_value(-128)
				}
			}
			'java/lang/Character' {
				statics = {
					'MAX_VALUE': core.char_value(u16(65535))
					'MIN_VALUE': core.char_value(u16(0))
				}
			}
			'java/lang/Double' {
				statics = {
					'MAX_VALUE':         core.double_value(math.f64_from_bits(0x7FEFFFFFFFFFFFFF))
					'MIN_VALUE':         core.double_value(math.f64_from_bits(1))
					'POSITIVE_INFINITY': core.double_value(math.inf(1))
					'NEGATIVE_INFINITY': core.double_value(-math.inf(1))
					'NaN':               core.double_value(math.inf(1) * 0.0)
				}
			}
			'java/lang/Float' {
				statics = {
					'MAX_VALUE':         core.float_value(math.f32_from_bits(0x7F7FFFFF))
					'MIN_VALUE':         core.float_value(math.f32_from_bits(1))
					'POSITIVE_INFINITY': core.float_value(f32(math.inf(1)))
					'NEGATIVE_INFINITY': core.float_value(-f32(math.inf(1)))
					'NaN':               core.float_value(f32(math.inf(1)) * f32(0.0))
				}
			}
		}
		// every wrapper exposes TYPE = the primitive Class mirror
		prim := s.prim_name
		mut hook := fn [prim] (mut vm core.Vm, mut rc &core.RuntimeClass) ! {
			tm := vm.alloc_class_mirror(prim)!
			vm.set_static_slot_rc(mut rc, 'TYPE', core.reference_value(tm))!
		}
		mut fields := [core.jdk_field('value', s.value_desc),
			core.jdk_static_field('TYPE', 'Ljava/lang/Class;')]
		if s.cls == 'java/lang/Boolean' {
			fields << core.jdk_static_field('FALSE', 'Ljava/lang/Boolean;')
			fields << core.jdk_static_field('TRUE', 'Ljava/lang/Boolean;')
			hook = fn (mut vm core.Vm, mut rc &core.RuntimeClass) ! {
				tm := vm.alloc_class_mirror('boolean')!
				vm.set_static_slot_rc(mut rc, 'TYPE', core.reference_value(tm))!
				f := vm.alloc_instance('java/lang/Boolean', 1)!
				vm.heap(f)!.slots[0] = core.bool_value(false)
				t := vm.alloc_instance('java/lang/Boolean', 1)!
				vm.heap(t)!.slots[0] = core.bool_value(true)
				vm.set_static_slot_rc(mut rc, 'FALSE', core.reference_value(f))!
				vm.set_static_slot_rc(mut rc, 'TRUE', core.reference_value(t))!
			}
		}
		init_hook = hook
		ifaces := if s.cls in ['java/lang/Integer', 'java/lang/Long', 'java/lang/Double'] {
			['java/lang/Comparable', 'java/lang/constant/Constable', 'java/lang/constant/ConstantDesc']
		} else if s.cls in ['java/lang/Boolean', 'java/lang/Character'] {
			['java/lang/Comparable', 'java/io/Serializable']
		} else {
			['java/lang/Comparable']
		}
		vm.register_jdk_class(
			name:    s.cls
			super_c: 'java/lang/Number'
			ifaces:  ifaces
			fields:  fields
			statics: statics
			init:    init_hook
		)
	}
	vm.register_jdk_class(core.JdkClass{ name: 'java/lang/Number', super_c: 'java/lang/Object', ifaces: ['java/io/Serializable'] })
	register_wrapper_hash(mut vm)
}

// register_wrapper_hash adds value-based equals/hashCode for the wrappers —
// without them, boxed keys in HashMap/HashSet use identity semantics.
fn register_wrapper_hash(mut vm core.Vm) {
	for s in wrapper_specs() {
		spec := s
		vm.register_native(spec.cls, 'hashCode', '()I',
			fn [spec] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class(spec.cls)!
				v := vm.inst_slot(rc, ctx.receiver, 'value:${spec.value_desc}') or { core.int_value(0) }
				if spec.value_desc == 'D' {
					bits := math.f64_bits(v.f)
					return core.int_value_i64(i64(u32(bits >> 32)) ^ i64(u32(bits)))
				}
				if spec.value_desc == 'F' {
					return core.int_value_i64(i64(math.f32_bits(f32(v.f))))
				}
				if spec.value_desc == 'J' {
					return core.int_value_i64((v.i & 0xFFFFFFFF) ^ ((v.i >> 32) & 0xFFFFFFFF))
				}
				return core.int_value_i64(v.i)
			})
		vm.register_native(spec.cls, 'equals', '(Ljava/lang/Object;)Z',
			fn [spec] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				o := vm.heap(args[0].ref)!
				if o.class_name != spec.cls {
					return core.bool_value(false)
				}
				rc := vm.resolve_class(spec.cls)!
				mine := vm.inst_slot(rc, ctx.receiver, 'value:${spec.value_desc}') or { core.int_value(0) }
				theirs := vm.inst_slot(rc, args[0].ref, 'value:${spec.value_desc}') or { core.int_value(0) }
				if spec.value_desc == 'D' {
					return core.bool_value(mine.f == theirs.f)
				}
				if spec.value_desc == 'F' {
					return core.bool_value(f32(mine.f) == f32(theirs.f))
				}
				return core.bool_value(mine.i == theirs.i)
			})
	}
}

fn wrapper_specs() []WrapperShape {
	return [
		WrapperShape{ cls: 'java/lang/Integer', prim: 'I', prim_name: 'int', unbox: 'intValue', value_desc: 'I' },
		WrapperShape{ cls: 'java/lang/Long', prim: 'J', prim_name: 'long', unbox: 'longValue', value_desc: 'J' },
		WrapperShape{ cls: 'java/lang/Short', prim: 'S', prim_name: 'short', unbox: 'shortValue', value_desc: 'S' },
		WrapperShape{ cls: 'java/lang/Byte', prim: 'B', prim_name: 'byte', unbox: 'byteValue', value_desc: 'B' },
		WrapperShape{ cls: 'java/lang/Float', prim: 'F', prim_name: 'float', unbox: 'floatValue', value_desc: 'F' },
		WrapperShape{ cls: 'java/lang/Double', prim: 'D', prim_name: 'double', unbox: 'doubleValue', value_desc: 'D' },
		WrapperShape{ cls: 'java/lang/Boolean', prim: 'Z', prim_name: 'boolean', unbox: 'booleanValue', value_desc: 'Z' },
		WrapperShape{ cls: 'java/lang/Character', prim: 'C', prim_name: 'char', unbox: 'charValue', value_desc: 'C' },
	]
}

pub fn register_wrapper(mut vm core.Vm) ! {
	register_wrapper_shapes(mut vm)
	register_wrapper_natives(mut vm)!
	register_int_bitops(mut vm)
	register_long_natives(mut vm)
	register_double_natives(mut vm)
	register_float_natives(mut vm)
	register_boolean_natives(mut vm)
	register_character_natives(mut vm)
	register_parse_helpers(mut vm)
}

// java.lang wrapper classes: box/unbox, parse, compare, bitops.

fn java_parse_int_checked(mut vm core.Vm, mut ts &core.ThreadState, s string, radix int, bits int) !i64 {
	if s == '' {
		return vm.throw_java(mut ts, 'java/lang/NumberFormatException', 'For input string: "${s}"')
	}
	v := strconv.parse_int(s, radix, bits) or {
		return vm.throw_java(mut ts, 'java/lang/NumberFormatException', 'For input string: "${s}"')
	}
	return v
}

fn register_wrapper_natives(mut vm core.Vm) ! {
	// valueOf + unboxing for each wrapper
	specs := [
		WrapperSpec{ cls: 'java/lang/Integer', prim: 'I', unbox: 'intValue', value_desc: 'I' },
		WrapperSpec{ cls: 'java/lang/Long', prim: 'J', unbox: 'longValue', value_desc: 'J' },
		WrapperSpec{ cls: 'java/lang/Short', prim: 'S', unbox: 'shortValue', value_desc: 'S' },
		WrapperSpec{ cls: 'java/lang/Byte', prim: 'B', unbox: 'byteValue', value_desc: 'B' },
		WrapperSpec{ cls: 'java/lang/Float', prim: 'F', unbox: 'floatValue', value_desc: 'F' },
		WrapperSpec{ cls: 'java/lang/Double', prim: 'D', unbox: 'doubleValue', value_desc: 'D' },
		WrapperSpec{ cls: 'java/lang/Boolean', prim: 'Z', unbox: 'booleanValue', value_desc: 'Z' },
		WrapperSpec{ cls: 'java/lang/Character', prim: 'C', unbox: 'charValue', value_desc: 'C' },
	]
	for s in specs {
		spec := s
		short_cls := spec.cls[10..]
		box_desc := '(${spec.prim})Ljava/lang/${short_cls};'
		cls := spec.cls
		vm.register_native(spec.cls, 'valueOf', box_desc, fn [cls] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			// JLS 5.1.7: byte/short/int/long boxes for -128..127 must be
			// cached so identity comparisons on small values match Java
			if cls in ['java/lang/Byte', 'java/lang/Short', 'java/lang/Integer', 'java/lang/Long'] {
				v := args[0].i
				if v >= -128 && v <= 127 {
					vm.inner.juc_sync.lock()
					if cached := vm.inner.box_cache[v] {
						vm.inner.juc_sync.unlock()
						return core.reference_value(cached)
					}
					vm.inner.juc_sync.unlock()
					ref := vm.alloc_instance(cls, 1)!
					mut o := vm.heap(ref)!
					o.slots[0] = args[0]
					vm.inner.juc_sync.lock()
					if existing := vm.inner.box_cache[v] {
						vm.inner.juc_sync.unlock()
						return core.reference_value(existing)
					}
					vm.inner.box_cache[v] = ref
					vm.inner.juc_sync.unlock()
					return core.reference_value(ref)
				}
			}
			ref := vm.alloc_instance(cls, 1)!
			mut o := vm.heap(ref)!
			o.slots[0] = args[0]
			return core.reference_value(ref)
		})
		wcls := spec.cls
		wprim := spec.value_desc
		vm.register_native(spec.cls, spec.unbox, '()${spec.prim}', fn [wcls, wprim] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(wcls)!
			return vm.inst_slot(rc, ctx.receiver, 'value:${wprim}')!
		})
		wcls2 := spec.cls
		wprim2 := spec.value_desc
		wpd := spec.prim
		vm.register_native(spec.cls, 'toString', '()Ljava/lang/String;', fn [wcls2, wprim2, wpd] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class(wcls2)!
			v := vm.inst_slot(rc, ctx.receiver, 'value:${wprim2}')!
			s := wrapper_value_string(wpd, v)
			return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(s))!)
		})
	}
	// Number abstract methods on Number (delegate fails — wrappers implement)
	// Integer specific
	vm.register_jdk_class(
		name:    'java/lang/Number'
		methods: [
			core.jdk_method('intValue', '()I', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value(0)
			}),
		]
	)

	vm.register_jdk_class(
		name:    'java/lang/Integer'
		methods: [
			core.jdk_method('parseInt', '(Ljava/lang/String;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				v := java_parse_int_checked(mut vm, mut ctx.thread, s, 10, 32)!
				return core.int_value_i64(v)
			}),
			core.jdk_method('parseInt', '(Ljava/lang/String;I)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				v := java_parse_int_checked(mut vm, mut ctx.thread, s, int(args[1].i), 32)!
				return core.int_value_i64(v)
			}),
			core.jdk_method('toString', '(I)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(args[0].i.str()))!)
			}),
			core.jdk_method('toString', '(II)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := strconv.format_int(args[0].i, int(args[1].i))
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(s))!)
			}),
			core.jdk_method('toHexString', '(I)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := hex_str(u32(args[0].i))
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(s))!)
			}),
			core.jdk_method('toBinaryString', '(I)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := binary_str(u32(args[0].i))
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(s))!)
			}),
			core.jdk_method('toOctalString', '(I)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := oct_str(u32(args[0].i))
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(s))!)
			}),
			core.jdk_method('compare', '(II)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(if args[0].i < args[1].i {
					-1
				} else if args[0].i > args[1].i {
					1
				} else {
					0
				})
			}),
			core.jdk_method('compareTo', '(Ljava/lang/Object;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Integer')!
				a := vm.inst_slot(rc, ctx.receiver, 'value:I')!
				b := vm.inst_slot(rc, args[0].ref, 'value:I')!
				return core.int_value_i64(if a.i < b.i {
					-1
				} else if a.i > b.i {
					1
				} else {
					0
				})
			}),
			core.jdk_method('max', '(II)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(if args[0].i >= args[1].i { args[0].i } else { args[1].i })
			}),
			core.jdk_method('min', '(II)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(if args[0].i <= args[1].i { args[0].i } else { args[1].i })
			}),
		]
	)

	register_int_bitops(mut vm)
	register_long_natives(mut vm)
	register_double_natives(mut vm)
	register_float_natives(mut vm)
	register_boolean_natives(mut vm)
	register_character_natives(mut vm)
	register_parse_helpers(mut vm)
}

struct WrapperSpec {
	cls        string
	prim       string
	unbox      string
	value_desc string
}

fn wrapper_value_string(prim string, v core.JavaValue) string {
	match prim {
		'I' { return v.i.str() }
		'J' { return v.i.str() }
		'S', 'B' { return v.i.str() }
		'F' { return core.java_float_str(f32(v.f)) }
		'D' { return core.java_double_str(v.f) }
		'Z' { return if v.i != 0 { 'true' } else { 'false' } }
		'C' { return core.units_to_string([]u16{len: 1, init: u16(v.i)}) }
		else { return v.i.str() }
	}
}

fn hex_str(v u32) string {
	if v == 0 {
		return '0'
	}
	digits := '0123456789abcdef'
	mut out := []u8{}
	mut x := v
	for x > 0 {
		out << digits[x & 0xF]
		x >>= 4
	}
	out.reverse()
	return out.bytestr()
}

fn binary_str(v u32) string {
	if v == 0 {
		return '0'
	}
	mut out := []u8{}
	mut x := v
	for x > 0 {
		out << u8(`0` + (x & 1))
		x >>= 1
	}
	out.reverse()
	return out.bytestr()
}

fn oct_str(v u32) string {
	if v == 0 {
		return '0'
	}
	mut out := []u8{}
	mut x := v
	for x > 0 {
		out << u8(`0` + (x & 7))
		x >>= 3
	}
	out.reverse()
	return out.bytestr()
}

fn register_int_bitops(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/Integer'
		methods: [
			core.jdk_method('bitCount', '(I)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value(mbits.ones_count_32(u32(args[0].i)))
			}),
			core.jdk_method('numberOfLeadingZeros', '(I)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value(mbits.leading_zeros_32(u32(args[0].i)))
			}),
			core.jdk_method('numberOfTrailingZeros', '(I)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value(mbits.trailing_zeros_32(u32(args[0].i)))
			}),
			core.jdk_method('rotateLeft', '(II)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.jint(i64(mbits.rotate_left_32(u32(args[0].i), int(args[1].i & 31)))))
			}),
			core.jdk_method('rotateRight', '(II)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.jint(i64(mbits.rotate_left_32(u32(args[0].i), 32 - int(args[1].i & 31)))))
			}),
			core.jdk_method('reverse', '(I)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.jint(i64(mbits.reverse_32(u32(args[0].i)))))
			}),
			core.jdk_method('highestOneBit', '(I)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				x := u32(args[0].i)
				return core.int_value_i64(core.jint(i64(if x == 0 {
					0
				} else {
					u32(1) << (31 - mbits.leading_zeros_32(x))
				})))
			}),
			core.jdk_method('lowestOneBit', '(I)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.jint(args[0].i & (-args[0].i)))
			}),
		]
	)
}

fn register_long_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/Long'
		methods: [
			core.jdk_method('parseLong', '(Ljava/lang/String;)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				v := java_parse_int_checked(mut vm, mut ctx.thread, s, 10, 64)!
				return core.long_value(v)
			}),
			core.jdk_method('parseLong', '(Ljava/lang/String;I)J', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				v := java_parse_int_checked(mut vm, mut ctx.thread, s, int(args[1].i), 64)!
				return core.long_value(v)
			}),
			core.jdk_method('toString', '(J)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(args[0].i.str()))!)
			}),
			core.jdk_method('compare', '(JJ)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(if args[0].i < args[1].i {
					-1
				} else if args[0].i > args[1].i {
					1
				} else {
					0
				})
			}),
			core.jdk_method('bitCount', '(J)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value(mbits.ones_count_64(u64(args[0].i)))
			}),
			core.jdk_method('numberOfLeadingZeros', '(J)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value(mbits.leading_zeros_64(u64(args[0].i)))
			}),
			core.jdk_method('numberOfTrailingZeros', '(J)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value(mbits.trailing_zeros_64(u64(args[0].i)))
			}),
		]
	)
}

fn register_double_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/Double'
		methods: [
			core.jdk_method('toString', '(D)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(core.java_double_str(args[0].f)))!)
			}),
			core.jdk_method('isNaN', '(D)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(math.is_nan(args[0].f))
			}),
			core.jdk_method('isInfinite', '(D)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(math.is_inf(args[0].f, 1) || math.is_inf(args[0].f, -1))
			}),
			core.jdk_method('compare', '(DD)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				ba := math.f64_bits(args[0].f)
				bb := math.f64_bits(args[1].f)
				return core.int_value_i64(if ba < bb {
					-1
				} else if ba > bb {
					1
				} else {
					0
				})
			}),
			core.jdk_method('doubleToLongBits', '(D)J', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.long_value(i64(math.f64_bits(args[0].f)))
			}),
			core.jdk_method('doubleToRawLongBits', '(D)J', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.long_value(i64(math.f64_bits(args[0].f)))
			}),
			core.jdk_method('longBitsToDouble', '(J)D', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.double_value(math.f64_from_bits(u64(args[0].i)))
			}),
			core.jdk_method('valueOf', '(D)Ljava/lang/Double;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return alloc_box(mut vm, 'java/lang/Double', args[0])
			}),
			core.jdk_method('parseDouble', '(Ljava/lang/String;)D', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				return core.double_value(java_parse_double(mut vm, mut ctx.thread, s)!)
			}),
		]
	)
}

fn register_float_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/Float'
		methods: [
			core.jdk_method('toString', '(F)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(core.java_float_str(f32(args[0].f))))!)
			}),
			core.jdk_method('isNaN', '(F)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(math.is_nan(f64(f32(args[0].f))))
			}),
			core.jdk_method('floatToIntBits', '(F)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.jint(i64(math.f32_bits(f32(args[0].f)))))
			}),
			core.jdk_method('intBitsToFloat', '(I)F', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.float_value(math.f32_from_bits(u32(args[0].i)))
			}),
			core.jdk_method('valueOf', '(F)Ljava/lang/Float;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return alloc_box(mut vm, 'java/lang/Float', args[0])
			}),
			core.jdk_method('parseFloat', '(Ljava/lang/String;)F', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				return core.float_value(f32(java_parse_double(mut vm, mut ctx.thread, s)!))
			}),
		]
	)
}

fn register_boolean_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/Boolean'
		methods: [
			core.jdk_method('parseBoolean', '(Ljava/lang/String;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				s := vm.string_of_ref(args[0].ref)!
				return core.bool_value(s == 'true')
			}),
			core.jdk_method('valueOf', '(Z)Ljava/lang/Boolean;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return alloc_box(mut vm, 'java/lang/Boolean', args[0])
			}),
			core.jdk_method('toString', '(Z)Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(if args[0].i != 0 {
					'true'
				} else {
					'false'
				}))!)
			}),
		]
	)
}

fn register_character_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/Character'
		methods: [
			core.jdk_method('valueOf', '(C)Ljava/lang/Character;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return alloc_box(mut vm, 'java/lang/Character', args[0])
			}),
			core.jdk_method('isDigit', '(C)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(args[0].i >= `0` && args[0].i <= `9`)
			}),
			core.jdk_method('isLetter', '(C)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				c := u8(args[0].i)
				return core.bool_value((c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`))
			}),
			core.jdk_method('isWhitespace', '(C)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				c := args[0].i
				return core.bool_value(c == ` ` || c == `\t` || c == `\n` || c == `\r` || c == `\x0C`)
			}),
			core.jdk_method('isUpperCase', '(C)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(args[0].i >= `A` && args[0].i <= `Z`)
			}),
			core.jdk_method('isLowerCase', '(C)Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(args[0].i >= `a` && args[0].i <= `z`)
			}),
			core.jdk_method('toUpperCase', '(C)C', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				c := args[0].i
				return core.char_value(u16(if c >= `a` && c <= `z` { c - 32 } else { c }))
			}),
			core.jdk_method('toLowerCase', '(C)C', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				c := args[0].i
				return core.char_value(u16(if c >= `A` && c <= `Z` { c + 32 } else { c }))
			}),
			core.jdk_method('getNumericValue', '(C)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				c := args[0].i
				if c >= `0` && c <= `9` {
					return core.int_value_i64(c - `0`)
				}
				if c >= `a` && c <= `z` {
					return core.int_value_i64(c - `a` + 10)
				}
				if c >= `A` && c <= `Z` {
					return core.int_value_i64(c - `A` + 10)
				}
				return core.int_value(-1)
			}),
			core.jdk_method('digit', '(CI)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				c := args[0].i
				radix := args[1].i
				v := if c >= `0` && c <= `9` {
					c - `0`
				} else if c >= `a` && c <= `z` {
					c - `a` + 10
				} else if c >= `A` && c <= `Z` {
					c - `A` + 10
				} else {
					-1
				}
				if v < 0 || v >= radix {
					return core.int_value(-1)
				}
				return core.int_value_i64(v)
			}),
			core.jdk_method('forDigit', '(II)C', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				v := args[0].i
				radix := args[1].i
				if radix < 2 || radix > 36 || v < 0 || v >= radix {
					return core.char_value(u16(0))
				}
				c := if v < 10 { `0` + v } else { `a` + v - 10 }
				return core.char_value(u16(c))
			}),
		]
	)
}

fn alloc_box(mut vm core.Vm, cls string, v core.JavaValue) !core.JavaValue {
	ref := vm.alloc_instance(cls, 1)!
	mut o := vm.heap(ref)!
	o.slots[0] = v
	return core.reference_value(ref)
}

fn java_parse_double(mut vm core.Vm, mut ts &core.ThreadState, s string) !f64 {
	st := s.trim_space()
	if st == 'NaN' {
		return math.inf(1) * 0.0
	}
	if st == 'Infinity' || st == '+Infinity' {
		return math.inf(1)
	}
	if st == '-Infinity' {
		return -math.inf(1)
	}
	v := strconv.atof64(st, strconv.AtoF64Param{}) or {
		return vm.throw_java(mut ts, 'java/lang/NumberFormatException', 'For input string: "${s}"')
	}
	return v
}

fn register_parse_helpers(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/Short'
		methods: [
			core.jdk_method('parseShort', '(Ljava/lang/String;)S', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				v := java_parse_int_checked(mut vm, mut ctx.thread, s, 10, 16)!
				return core.short_value(i16(v))
			}),
		]
	)

	vm.register_jdk_class(
		name:    'java/lang/Byte'
		methods: [
			core.jdk_method('parseByte', '(Ljava/lang/String;)B', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				v := java_parse_int_checked(mut vm, mut ctx.thread, s, 10, 8)!
				return core.byte_value(i8(v))
			}),
		]
	)
}
