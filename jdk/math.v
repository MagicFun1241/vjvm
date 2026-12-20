module jdk

import math
import vjvm.core

// java.lang.Math / StrictMath natives and the java_random source.

fn register_math_shapes(mut vm core.Vm) {
	pi_e := {
		'PI': core.double_value(math.pi)
		'E':  core.double_value(math.e)
	}
	vm.register_jdk_class(
		name:    'java/lang/Math'
		super_c: 'java/lang/Object'
		statics: pi_e
	)
	vm.register_jdk_class(
		name:    'java/lang/StrictMath'
		super_c: 'java/lang/Object'
		statics: pi_e
	)
}

pub fn register_math(mut vm core.Vm) {
	register_math_shapes(mut vm)
	register_math_natives(mut vm)
}

fn math_fn_1(name string, x f64) f64 {
	return match name {
		'sqrt' { math.sqrt(x) }
		'cbrt' { math.cbrt(x) }
		'exp' { math.exp(x) }
		'log' { math.log(x) }
		'log10' { math.log10(x) }
		'sin' { math.sin(x) }
		'cos' { math.cos(x) }
		'tan' { math.tan(x) }
		'asin' { math.asin(x) }
		'acos' { math.acos(x) }
		'atan' { math.atan(x) }
		'sinh' { math.sinh(x) }
		'cosh' { math.cosh(x) }
		'tanh' { math.tanh(x) }
		'floor' { math.floor(x) }
		'ceil' { math.ceil(x) }
		else { x }
	}
}

fn math_fn_2(name string, a f64, b f64) f64 {
	return match name {
		'pow' { math.pow(a, b) }
		'atan2' { math.atan2(a, b) }
		'hypot' { math.hypot(a, b) }
		else { a }
	}
}

fn register_math_natives(mut vm core.Vm) {
	ones := ['sqrt', 'cbrt', 'exp', 'log', 'log10', 'sin', 'cos', 'tan', 'asin', 'acos', 'atan',
		'sinh', 'cosh', 'tanh', 'floor', 'ceil']
	for name in ones {
		nm := name
		desc := '(D)D'
		vm.register_native('java/lang/Math', name, desc, fn [nm] (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return core.double_value(math_fn_1(nm, args[0].f))
		})
		vm.register_native('java/lang/StrictMath', name, desc, fn [nm] (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return core.double_value(math_fn_1(nm, args[0].f))
		})
	}
	twos := ['pow', 'atan2', 'hypot']
	for name in twos {
		nm := name
		vm.register_native('java/lang/Math', name, '(DD)D', fn [nm] (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return core.double_value(math_fn_2(nm, args[0].f, args[1].f))
		})
		vm.register_native('java/lang/StrictMath', name, '(DD)D', fn [nm] (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return core.double_value(math_fn_2(nm, args[0].f, args[1].f))
		})
	}
	abs_d := fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
		return core.double_value(math.abs(args[0].f))
	}
	vm.register_jdk_class(
		name:    'java/lang/Math'
		methods: [
			core.jdk_method('abs', '(D)D', abs_d),
		]
	)

	vm.register_jdk_class(
		name:    'java/lang/StrictMath'
		methods: [
			core.jdk_method('abs', '(D)D', abs_d),
		]
	)

	vm.register_jdk_class(
		name:    'java/lang/Math'
		methods: [
			core.jdk_method('abs', '(F)F', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.float_value(math.abs(f32(args[0].f)))
			}),
		]
	)

	vm.register_jdk_class(
		name:    'java/lang/StrictMath'
		methods: [
			core.jdk_method('abs', '(F)F', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.float_value(math.abs(f32(args[0].f)))
			}),
		]
	)

	vm.register_jdk_class(
		name:    'java/lang/Math'
		methods: [
			core.jdk_method('abs', '(I)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.jint(if args[0].i < 0 {
					-args[0].i
				} else {
					args[0].i
				}))
			}),
			core.jdk_method('abs', '(J)J', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.long_value(if args[0].i < 0 { -args[0].i } else { args[0].i })
			}),
		]
	)

	mm := ['max', 'min']
	for name in mm {
		is_max := name == 'max'
		vm.register_native('java/lang/Math', name, '(II)I', fn [is_max] (mut _vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return core.int_value_i64(if is_max {
				if args[0].i >= args[1].i { args[0].i } else { args[1].i }
			} else {
				if args[0].i <= args[1].i { args[0].i } else { args[1].i }
			})
		})
		vm.register_native('java/lang/Math', name, '(JJ)J', fn [is_max] (mut _vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return core.long_value(if is_max {
				if args[0].i >= args[1].i { args[0].i } else { args[1].i }
			} else {
				if args[0].i <= args[1].i { args[0].i } else { args[1].i }
			})
		})
		vm.register_native('java/lang/Math', name, '(DD)D', fn [is_max] (mut _vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			a := args[0].f
			b := args[1].f
			if math.is_nan(a) || math.is_nan(b) {
				return core.double_value(math.inf(1) * 0.0)
			}
			return core.double_value(if is_max { math.max(a, b) } else { math.min(a, b) })
		})
		vm.register_native('java/lang/Math', name, '(FF)F', fn [is_max] (mut _vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			a := f32(args[0].f)
			b := f32(args[1].f)
			return core.float_value(if is_max {
				if a >= b { a } else { b }
			} else {
				if a <= b { a } else { b }
			})
		})
	}
	vm.register_jdk_class(
		name:    'java/lang/Math'
		methods: [
			core.jdk_method('round', '(D)J', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				x := args[0].f
				if math.is_nan(x) {
					return core.long_value(0)
				}
				return core.long_value(core.float_to_java_long(x + 0.5))
			}),
			core.jdk_method('round', '(F)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				x := f64(f32(args[0].f))
				if math.is_nan(x) {
					return core.int_value(0)
				}
				return core.int_value_i64(core.float_to_java_int(x + 0.5))
			}),
			core.jdk_method('random', '()D', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.double_value(java_random(mut vm))
			}),
			core.jdk_method('toIntExact', '(J)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				v := args[0].i
				if v > 2147483647 || v < -2147483648 {
					return core.VmError{ kind: .runtime, message: 'ArithmeticException overflow', offset: -1 }
				}
				return core.int_value_i64(v)
			}),
			core.jdk_method('floorDiv', '(II)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[1].i == 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/ArithmeticException', '/ by zero')
				}
				mut q := core.jint(args[0].i / args[1].i)
				mut r := core.jint(args[0].i % args[1].i)
				if r != 0 && (r < 0) != (args[1].i < 0) {
					q = core.jint(q - 1)
				}
				return core.int_value_i64(q)
			}),
			core.jdk_method('floorMod', '(II)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if args[1].i == 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/ArithmeticException', '/ by zero')
				}
				mut r := core.jint(args[0].i % args[1].i)
				if r != 0 && (r < 0) != (args[1].i < 0) {
					r = core.jint(r + args[1].i)
				}
				return core.int_value_i64(r)
			}),
		]
	)
}

fn java_random(mut vm core.Vm) f64 {
	vm.inner.rand_state ^= vm.inner.rand_state << 13
	vm.inner.rand_state ^= vm.inner.rand_state >> 7
	vm.inner.rand_state ^= vm.inner.rand_state << 17
	return f64(vm.inner.rand_state >> 11) / 9007199254740992.0
}
