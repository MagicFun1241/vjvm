module jdk

import time
import vjvm.core

// java.lang.System, java.io.PrintStream/InputStream natives.

// System/PrintStream/InputStream/Locale shapes. System.out/err/in and the
// Locale constants are heap objects, so they prefill via init hooks.
fn register_io_shapes(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/System'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_static_field('out', 'Ljava/io/PrintStream;'),
			core.jdk_static_field('err', 'Ljava/io/PrintStream;'),
			core.jdk_static_field('in', 'Ljava/io/InputStream;')]
		init:    fn (mut vm core.Vm, mut rc &core.RuntimeClass) ! {
			out := vm.alloc_instance('java/io/PrintStream', 0)!
			err := vm.alloc_instance('java/io/PrintStream', 0)!
			ins := vm.alloc_instance('java/io/InputStream', 0)!
			vm.set_static_slot_rc(mut rc, 'out', core.reference_value(out))!
			vm.set_static_slot_rc(mut rc, 'err', core.reference_value(err))!
			vm.set_static_slot_rc(mut rc, 'in', core.reference_value(ins))!
		}
	)
	vm.register_jdk_class(core.jdk_class('java/io/PrintStream', 'java/lang/Object'))
	vm.register_jdk_class(core.jdk_class('java/io/InputStream', 'java/lang/Object'))
	vm.register_jdk_class(
		name:    'java/util/Locale'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_static_field('ROOT', 'Ljava/util/Locale;'),
			core.jdk_static_field('ENGLISH', 'Ljava/util/Locale;'),
			core.jdk_static_field('US', 'Ljava/util/Locale;')]
		init:    fn (mut vm core.Vm, mut rc &core.RuntimeClass) ! {
			root := vm.alloc_instance('java/util/Locale', 0)!
			en := vm.alloc_instance('java/util/Locale', 0)!
			us := vm.alloc_instance('java/util/Locale', 0)!
			vm.set_static_slot_rc(mut rc, 'ROOT', core.reference_value(root))!
			vm.set_static_slot_rc(mut rc, 'ENGLISH', core.reference_value(en))!
			vm.set_static_slot_rc(mut rc, 'US', core.reference_value(us))!
		}
	)
}

pub fn register_io(mut vm core.Vm) {
	register_io_shapes(mut vm)
	register_system_natives(mut vm)
	register_printstream(mut vm)
}

// java.lang.System, java.io.PrintStream/InputStream natives.

fn register_system_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/System'
		methods: [
			core.jdk_method('arraycopy', '(Ljava/lang/Object;ILjava/lang/Object;II)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				system_arraycopy(mut vm, mut ctx.thread, args[0], args[1].i, args[2], args[3].i, args[4].i) or { return err }
				return core.void_value()
			}),
			core.jdk_method('identityHashCode', '(Ljava/lang/Object;)I', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.int_value(0)
				}
				return core.int_value_i64(core.jint(args[0].ref.id))
			}),
			core.jdk_method('currentTimeMillis', '()J', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.long_value(time.now().unix_milli())
			}),
			core.jdk_method('nanoTime', '()J', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.long_value(vm.inner.stopwatch.elapsed().nanoseconds())
			}),
			core.jdk_method('exit', '(I)V', fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				vm.system_exit(int(args[0].i))
				return core.VmError{ kind: .exit, message: 'System.exit(${args[0].i})', exit_code: int(args[0].i), offset: -1 }
			}),
			core.jdk_method('lineSeparator', '()Ljava/lang/String;', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units('\n'))!)
			}),
			core.jdk_method('getProperty', '(Ljava/lang/String;)Ljava/lang/String;', fn (vm &core.Vm, _ctx &core.NativeContext, args []core.JavaValue) !core.JavaValue {
				s := vm.string_of_ref(args[0].ref)!
				if s == 'line.separator' {
					return core.reference_value(vm.alloc_string_uninterned(core.string_to_units('\n'))!)
				}
				return core.null_value()
			}),
			core.jdk_method('gc', '()V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
		]
	)

	register_printstream(mut vm)
}

fn vm_print_line(mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue, newline bool) !core.JavaValue {
	mut s := ''
	if args.len == 1 {
		s = print_arg_string(vm, ctx, args[0])!
	}
	if newline {
		s = '${s}
'
	}
	vm.write_stdout(s)
	return core.void_value()
}

fn register_printstream(mut vm core.Vm) {
	// println/print overloads route through one formatter
	print_descs := ['()V', '(Ljava/lang/String;)V', '(I)V', '(J)V', '(Z)V', '(C)V', '(F)V', '(D)V',
		'([C)V', '(Ljava/lang/Object;)V']
	for d in print_descs {
		dd := d
		vm.register_native('java/io/PrintStream', 'println', dd, fn [dd] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			_ = dd
			return vm_print_line(mut vm, mut ctx, args, true)!
		})
		if dd != '()V' {
			vm.register_native('java/io/PrintStream', 'print', dd, fn [dd] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				_ = dd
				return vm_print_line(mut vm, mut ctx, args, false)!
			})
		}
	}
	vm.register_jdk_class(
		name:    'java/io/PrintStream'
		methods: [
			core.jdk_method('flush', '()V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
			core.jdk_method('printf', '(Ljava/lang/String;[Ljava/lang/Object;)Ljava/io/PrintStream;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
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
					mut o := vm.heap(v.ref)!
					if o.kind == .string {
						return core.units_to_string(o.units)
					}
					return vm.java_tostring_value(v.ref, mut ts)!
				}
				mut ts := ctx.thread
				s := core.java_format(fmt_s, jargs, conv, mut vm, mut ts) or { return err }
				vm.write_stdout(s)
				return core.reference_value(ctx.receiver)
			}),
		]
	)
}

fn print_arg_string(vm &core.Vm, ctx &core.NativeContext, v core.JavaValue) !string {
	if v.kind == .reference && v.ref.id == 0 {
		return 'null'
	}
	if v.kind == .reference {
		o := vm.heap(v.ref)!
		if o.kind == .string {
			return core.units_to_string(o.units)
		}
		if o.kind == .array {
			// arrays have no toString override in Java — Object.toString form
			return '${o.class_name.replace('/', '.')}@${core.jint(v.ref.id):x}'
		}
		return vm.java_tostring_value(v.ref, mut ctx.thread)!
	}
	match v.kind {
		.int, .byte, .short, .long { return v.i.str() }
		.boolean { return if v.i != 0 { 'true' } else { 'false' } }
		.char { return core.units_to_string([]u16{len: 1, init: u16(v.i)}) }
		.float { return core.java_float_str(f32(v.f)) }
		.double { return core.java_double_str(v.f) }
		else { return '' }
	}
}

// system_arraycopy with overlap handling and type checks.
fn system_arraycopy(mut vm core.Vm, mut ts &core.ThreadState, src core.JavaValue, src_pos i64, dst core.JavaValue, dst_pos i64, len i64) ! {
	if core.is_null(src) || core.is_null(dst) {
		return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'arraycopy on null array')
	}
	so := vm.heap(src.ref)!
	mut dobj := vm.heap(dst.ref)!
	if so.kind != .array || dobj.kind != .array {
		return vm.throw_java(mut ts, 'java/lang/ArrayStoreException', 'arraycopy on non-array')
	}
	if src_pos < 0 || dst_pos < 0 || len < 0 || src_pos + len > i64(so.arr.len) || dst_pos + len > i64(dobj.arr.len) {
		return vm.throw_java(mut ts, 'java/lang/ArrayIndexOutOfBoundsException', 'arraycopy bounds')
	}
	// element type compatibility
	if so.elem_desc != dobj.elem_desc && so.elem_kind == .reference && dobj.elem_kind == .reference {
		for i := 0; i < int(len); i++ {
			v := so.arr[int(src_pos) + i]
			if !core.is_null(v) && !vm.ref_is_instance(v.ref, dobj.elem_desc)! {
				return vm.throw_java(mut ts, 'java/lang/ArrayStoreException', 'incompatible element types')
			}
		}
	}
	cp := so.arr[int(src_pos)..int(src_pos + len)].clone()
	for i := 0; i < int(len); i++ {
		dobj.arr[int(dst_pos) + i] = cp[i]
	}
}

// --------------------------------------------------------------------------
// Thread natives
// --------------------------------------------------------------------------
