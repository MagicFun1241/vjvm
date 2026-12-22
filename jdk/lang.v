module jdk

import vjvm.core

// java.lang natives: Object, Class, Throwable, Enum, plus the class-shape
// registry for synthesized JDK types (marker interfaces, exception hierarchy).

pub fn register_lang(mut vm core.Vm) {
	register_class_shapes(mut vm)
	register_object_natives(mut vm)
	register_class_natives(mut vm)
	register_throwable_natives(mut vm)
	register_enum_natives(mut vm)
}

// Class shapes for java.lang and the marker interfaces: no natives of their
// own, they exist so instanceof/checkcast/ reflection resolve.
fn register_class_shapes(mut vm core.Vm) {
	marker_ifaces := [
		'java/lang/Cloneable',
		'java/io/Serializable',
		'java/lang/CharSequence',
		'java/lang/Comparable',
		'java/lang/constant/Constable',
		'java/lang/constant/ConstantDesc',
		'java/lang/Iterable',
		'java/lang/Runnable',
		'java/lang/Record',
		'java/util/Map',
		'java/util/Iterator',
		'java/util/Comparator',
		'java/util/function/Function',
		'java/util/function/Supplier',
		'java/util/function/Consumer',
		'java/util/function/Predicate',
		'java/util/function/BiFunction',
		'java/util/function/IntUnaryOperator',
		'java/util/function/IntBinaryOperator',
		'java/util/function/IntPredicate',
		'java/util/function/IntSupplier',
		'java/util/function/IntFunction',
		'java/util/function/IntConsumer',
		'java/util/function/ToIntFunction',
		'java/util/function/ToLongFunction',
		'java/util/function/ToDoubleFunction',
		'java/util/function/DoubleUnaryOperator',
		'java/util/function/LongUnaryOperator',
		'java/util/function/BiConsumer',
		'java/util/function/BiPredicate',
		'java/util/function/BooleanSupplier',
	]
	for n in marker_ifaces {
		vm.register_jdk_class(core.jdk_iface(n, []))
	}
	extended_ifaces := [
		['java/util/Collection', 'java/lang/Iterable'],
		['java/util/List', 'java/util/Collection'],
		['java/util/Set', 'java/util/Collection'],
		['java/util/ListIterator', 'java/util/Iterator'],
		['java/util/function/UnaryOperator', 'java/util/function/Function'],
		['java/util/function/BinaryOperator', 'java/util/function/BiFunction'],
	]
	for ext in extended_ifaces {
		vm.register_jdk_class(core.jdk_iface(ext[0], [ext[1]]))
	}
	plain_classes := [
		['java/lang/Exception', 'java/lang/Throwable'],
		['java/lang/Error', 'java/lang/Throwable'],
		['java/lang/RuntimeException', 'java/lang/Exception'],
		['java/lang/NullPointerException', 'java/lang/RuntimeException'],
		['java/lang/ArithmeticException', 'java/lang/RuntimeException'],
		['java/lang/ClassCastException', 'java/lang/RuntimeException'],
		['java/lang/ArrayStoreException', 'java/lang/RuntimeException'],
		['java/lang/IllegalArgumentException', 'java/lang/RuntimeException'],
		['java/lang/NumberFormatException', 'java/lang/IllegalArgumentException'],
		['java/lang/IllegalStateException', 'java/lang/RuntimeException'],
		['java/lang/UnsupportedOperationException', 'java/lang/RuntimeException'],
		['java/lang/IndexOutOfBoundsException', 'java/lang/RuntimeException'],
		['java/lang/ArrayIndexOutOfBoundsException', 'java/lang/IndexOutOfBoundsException'],
		['java/lang/StringIndexOutOfBoundsException', 'java/lang/IndexOutOfBoundsException'],
		['java/lang/NegativeArraySizeException', 'java/lang/RuntimeException'],
		['java/util/NoSuchElementException', 'java/lang/RuntimeException'],
		['java/util/ConcurrentModificationException', 'java/lang/RuntimeException'],
		['java/lang/InterruptedException', 'java/lang/Exception'],
		['java/lang/CloneNotSupportedException', 'java/lang/Exception'],
		['java/lang/IllegalMonitorStateException', 'java/lang/RuntimeException'],
		['java/lang/IllegalThreadStateException', 'java/lang/IllegalArgumentException'],
		['java/lang/ReflectiveOperationException', 'java/lang/Exception'],
		['java/lang/ClassNotFoundException', 'java/lang/ReflectiveOperationException'],
		['java/lang/NoSuchMethodException', 'java/lang/ReflectiveOperationException'],
		['java/lang/InstantiationException', 'java/lang/ReflectiveOperationException'],
		['java/lang/IllegalAccessException', 'java/lang/ReflectiveOperationException'],
		['java/io/IOException', 'java/lang/Exception'],
		['java/lang/VirtualMachineError', 'java/lang/Error'],
		['java/lang/StackOverflowError', 'java/lang/VirtualMachineError'],
		['java/lang/OutOfMemoryError', 'java/lang/VirtualMachineError'],
		['java/lang/LinkageError', 'java/lang/Error'],
		['java/lang/InstantiationError', 'java/lang/LinkageError'],
		['java/lang/AssertionError', 'java/lang/Error'],
		['java/lang/StringBuilder', 'java/lang/Object'],
		['java/lang/StringBuffer', 'java/lang/Object'],
		['java/lang/invoke/MethodHandles', 'java/lang/Object'],
		['java/lang/invoke/MethodHandles$Lookup', 'java/lang/Object'],
		['java/lang/invoke/MethodType', 'java/lang/Object'],
		['java/lang/invoke/MethodHandle', 'java/lang/Object'],
	]
	for c in plain_classes {
		vm.register_jdk_class(core.jdk_class(c[0], c[1]))
	}
	vm.register_jdk_class(
		name:    'java/lang/Throwable'
		super_c: 'java/lang/Object'
		fields:  [core.jdk_field('detailMessage', 'Ljava/lang/String;'),
			core.jdk_field('cause', 'Ljava/lang/Throwable;')]
	)
	vm.register_jdk_class(
		name:    'java/lang/Enum'
		super_c: 'java/lang/Object'
		ifaces:  ['java/lang/Comparable', 'java/io/Serializable']
		fields:  [core.jdk_field('name', 'Ljava/lang/String;'), core.jdk_field('ordinal', 'I')]
	)
}

// java.lang natives: Object, Class, Throwable, Enum + class shapes.

fn register_object_natives(mut vm core.Vm) {
	// Object.wait / notify
	vm.register_jdk_class(
		name:    'java/lang/Object'
		methods: [
			core.jdk_method('<init>', '()V', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.void_value()
			}),
			core.jdk_method('getClass', '()Ljava/lang/Class;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				return core.reference_value(vm.class_mirror_for(o.def_loader, o.class_name)!)
			}),
			core.jdk_method('hashCode', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.jint(ctx.receiver.id))
			}),
			core.jdk_method('equals', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(args[0].ref.id == ctx.receiver.id)
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				name := core.simple_name(o.class_name).replace('/', '.')
				units := core.string_to_units('${name}@${core.jint(ctx.receiver.id):x}')
				return core.reference_value(vm.alloc_string_uninterned(units)!)
			}),
			core.jdk_method('clone', '()Ljava/lang/Object;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				r := ctx.receiver
				o := vm.heap(r)!
				rc := vm.resolve_class(o.class_name)!
				cloneable := vm.rc_is_instance(rc, 'java/lang/Cloneable')
				if !cloneable {
					return vm.throw_java(mut ctx.thread, 'java/lang/CloneNotSupportedException', core.simple_name(o.class_name))
				}
				nref := vm.alloc_instance(o.class_name, o.slots.len)!
				mut no := vm.heap(nref)!
				no.slots = o.slots.clone()
				no.units = o.units.clone()
				no.arr = o.arr.clone()
				return core.reference_value(nref)
			}),
			core.jdk_method('wait', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				vm.monitor_wait(ctx.receiver, mut ctx.thread, 0) or { return err }
				return core.void_value()
			}),
			core.jdk_method('wait', '(J)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				vm.monitor_wait(ctx.receiver, mut ctx.thread, args[0].i) or { return err }
				return core.void_value()
			}),
			core.jdk_method('wait', '(JI)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				mut ms := args[0].i
				if args[1].i > 0 {
					// nanos: round up to one extra ms when nonzero
					ms += if args[1].i > 0 { 1 } else { 0 }
				}
				vm.monitor_wait(ctx.receiver, mut ctx.thread, ms) or { return err }
				return core.void_value()
			}),
			core.jdk_method('notify', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				vm.monitor_notify(ctx.receiver, mut ctx.thread, false) or { return err }
				return core.void_value()
			}),
			core.jdk_method('notifyAll', '()V', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				vm.monitor_notify(ctx.receiver, mut ctx.thread, true) or { return err }
				return core.void_value()
			}),
		]
	)
}

fn register_class_natives(mut vm core.Vm) {
	// Class natives operate on java/lang/Class mirror instances
	vm.register_jdk_class(
		name:    'java/lang/Class'
		methods: [
			core.jdk_method('getName', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				units := core.string_to_units(core.class_dotted(o.mirror_of))
				return core.reference_value(vm.alloc_string_uninterned(units)!)
			}),
			core.jdk_method('getSimpleName', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				units := core.string_to_units(core.simple_name(o.mirror_of))
				return core.reference_value(vm.alloc_string_uninterned(units)!)
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				mn := o.mirror_of
				rc := vm.resolve_class(mn)!
				prefix := if rc.is_interface { 'interface ' } else { 'class ' }
				units := core.string_to_units('${prefix}${core.class_dotted(mn)}')
				return core.reference_value(vm.alloc_string_uninterned(units)!)
			}),
			core.jdk_method('getSuperclass', '()Ljava/lang/Class;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				rc := vm.resolve_class(o.mirror_of)!
				if s := rc.superc {
					return core.reference_value(s.mirror)
				}
				return core.null_value()
			}),
			core.jdk_method('isArray', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				return core.bool_value(o.mirror_of.starts_with('['))
			}),
			core.jdk_method('isInterface', '()Z', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				rc := vm.resolve_class(o.mirror_of)!
				return core.bool_value(rc.is_interface)
			}),
			core.jdk_method('isInstance', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				o := vm.heap(ctx.receiver)!
				return core.bool_value(vm.ref_is_instance(args[0].ref, o.mirror_of)!)
			}),
			core.jdk_method('getComponentType', '()Ljava/lang/Class;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				if !o.mirror_of.starts_with('[') {
					return core.null_value()
				}
				elem := core.array_element_descriptor(o.mirror_of)!
				if elem[0] == `L` {
					return core.reference_value(vm.class_mirror(core.descriptor_internal_name(elem))!)
				}
				if elem[0] == `[` {
					return core.reference_value(vm.class_mirror(elem)!)
				}
				// primitive component: mirror named 'int' etc. is not resolvable —
				// allocate a bare mirror object
				return core.reference_value(vm.alloc_class_mirror(elem)!)
			}),
			core.jdk_method('desiredAssertionStatus', '()Z', fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.bool_value(false)
			}),
		]
	)
}

fn register_throwable_natives(mut vm core.Vm) {
	throw_init_descs := ['()V', '(Ljava/lang/String;)V', '(Ljava/lang/String;Ljava/lang/Throwable;)V',
		'(Ljava/lang/Throwable;)V']
	for d in throw_init_descs {
		vm.register_native('java/lang/Throwable', '<init>', d, fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			rc := vm.resolve_class('java/lang/Throwable')!
			if args.len > 0 && args[0].kind == .reference && !core.is_null(args[0]) {
				vm.set_inst_slot(rc, ctx.receiver, 'detailMessage:Ljava/lang/String;', args[0])!
			}
			if args.len == 2 {
				vm.set_inst_slot(rc, ctx.receiver, 'cause:Ljava/lang/Throwable;', args[1])!
			}
			if args.len == 1 && args[0].kind == .reference {
				vm.set_inst_slot(rc, ctx.receiver, 'cause:Ljava/lang/Throwable;', core.null_value())!
			}
			mut o := vm.heap(ctx.receiver)!
			if o.trace == none {
				o.trace = vm.capture_trace(ctx.thread)
			}
			return core.void_value()
		})
	}
	vm.register_jdk_class(
		name:    'java/lang/Throwable'
		methods: [
			core.jdk_method('getMessage', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Throwable')!
				v := vm.inst_slot(rc, ctx.receiver, 'detailMessage:Ljava/lang/String;') or { return core.null_value() }
				if core.is_null(v) {
					return core.null_value()
				}
				return v
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				name := core.class_dotted(o.class_name)
				rc := vm.resolve_class('java/lang/Throwable')!
				mut s := name
				v := vm.inst_slot(rc, ctx.receiver, 'detailMessage:Ljava/lang/String;') or { core.null_value() }
				if !core.is_null(v) {
					s = '${s}: ${vm.string_of_ref(v.ref)!}'
				}
				return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(s))!)
			}),
			core.jdk_method('getLocalizedMessage', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				nf := vm.inner.natives['java/lang/Throwable.getMessage()Ljava/lang/String;'] or { return core.null_value() }
				return nf(mut vm, mut ctx, args) or { return core.null_value() }
			}),
			core.jdk_method('fillInStackTrace', '()Ljava/lang/Throwable;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				mut o := vm.heap(ctx.receiver)!
				o.trace = vm.capture_trace(ctx.thread)
				return core.reference_value(ctx.receiver)
			}),
			core.jdk_method('getStackTrace', '()[Ljava/lang/StackTraceElement;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				frames := o.trace or { []core.FrameSnapshot{} }
				arr := vm.alloc_array(.reference, 'Ljava/lang/StackTraceElement;', frames.len)!
				mut ao := vm.heap(arr)!
				for i, fr in frames {
					units := core.string_to_units('${core.class_dotted(fr.class)}.${fr.method}(${fr.line})')
					ao.arr[i] = core.reference_value(vm.alloc_string_uninterned(units)!)
				}
				return core.reference_value(arr)
			}),
			core.jdk_method('getCause', '()Ljava/lang/Throwable;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Throwable')!
				v := vm.inst_slot(rc, ctx.receiver, 'cause:Ljava/lang/Throwable;') or { return core.null_value() }
				return v
			}),
		]
	)
}

fn register_enum_natives(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/Enum'
		methods: [
			core.jdk_method('<init>', '(Ljava/lang/String;I)V', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Enum')!
				vm.set_inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;', args[0])!
				vm.set_inst_slot(rc, ctx.receiver, 'ordinal:I', args[1])!
				return core.void_value()
			}),
			core.jdk_method('name', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Enum')!
				return vm.inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;') or { return core.null_value() }
			}),
			core.jdk_method('ordinal', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Enum')!
				return vm.inst_slot(rc, ctx.receiver, 'ordinal:I') or { return core.int_value(0) }
			}),
			core.jdk_method('toString', '()Ljava/lang/String;', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Enum')!
				return vm.inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;') or { return core.null_value() }
			}),
			core.jdk_method('compareTo', '(Ljava/lang/Enum;)I', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				rc := vm.resolve_class('java/lang/Enum')!
				a := vm.inst_slot(rc, ctx.receiver, 'ordinal:I') or { core.int_value(0) }
				b := vm.inst_slot(rc, args[0].ref, 'ordinal:I') or { core.int_value(0) }
				return core.int_value_i64(if a.i < b.i {
					-1
				} else if a.i > b.i {
					1
				} else {
					0
				})
			}),
			core.jdk_method('equals', '(Ljava/lang/Object;)Z', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(args[0].ref.id == ctx.receiver.id)
			}),
			core.jdk_method('hashCode', '()I', fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				return core.int_value_i64(core.jint(ctx.receiver.id))
			}),
			core.jdk_method('valueOf', '(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/Enum;', fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'valueOf class')
				}
				co := vm.heap(args[0].ref)!
				s := vm.string_of(args[1]) or { '' }
				erc := vm.resolve_class(co.mirror_of)!
				key := s + ':L' + co.mirror_of + ';'
				slot := erc.static_slot[key] or {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'No enum constant ' + co.mirror_of + '.' + s)
				}
				return erc.statics[slot]
			}),
		]
	)
}

// --------------------------------------------------------------------------
// init hooks (static prefill for synthesized classes)
// --------------------------------------------------------------------------
