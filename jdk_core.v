module vjvm

import math
import math.bits as mbits
import strconv
import time

// Core JDK subset: synthesized java.* classes (Object, String, Throwable,
// wrappers, Thread, Enum, Math, System, Class, collections interfaces) and
// their native method implementations.

// --------------------------------------------------------------------------
// Synthesized class registry
// --------------------------------------------------------------------------

struct SynthSpec {
	name       string
	super_c    string
	ifaces     []string
	fields     []FieldInfo
	is_iface   bool
}

fn synth_specs() []SynthSpec {
	mut iface := fn (name string, ifaces []string) SynthSpec {
		return SynthSpec{ name: name, super_c: '', ifaces: ifaces, is_iface: true }
	}
	mut cls := fn (name string, super_c string) SynthSpec {
		return SynthSpec{ name: name, super_c: super_c }
	}
	mut f := fn (name string, desc string) FieldInfo {
		return FieldInfo{ access: acc_public, name: name, descriptor: desc, kind: field_descriptor_kind(desc) or { ValueKind.reference } }
	}
	mut sf := fn (name string, desc string) FieldInfo {
		return FieldInfo{ access: acc_public | acc_static, name: name, descriptor: desc, kind: field_descriptor_kind(desc) or { ValueKind.reference } }
	}
	return [
		iface('java/lang/Cloneable', []),
		iface('java/io/Serializable', []),
		iface('java/lang/CharSequence', []),
		iface('java/lang/Comparable', []),
		iface('java/lang/Iterable', []),
		iface('java/lang/Runnable', []),
		iface('java/lang/Record', []),
		iface('java/util/Collection', ['java/lang/Iterable']),
		iface('java/util/List', ['java/util/Collection']),
		iface('java/util/Set', ['java/util/Collection']),
		iface('java/util/Map', []),
		iface('java/util/Iterator', []),
		iface('java/util/ListIterator', ['java/util/Iterator']),
		iface('java/util/Comparator', []),
		iface('java/util/function/Function', []),
		iface('java/util/function/Supplier', []),
		iface('java/util/function/Consumer', []),
		iface('java/util/function/Predicate', []),
		iface('java/util/function/BiFunction', []),
		iface('java/util/function/UnaryOperator', ['java/util/function/Function']),
		iface('java/util/function/BinaryOperator', ['java/util/function/BiFunction']),
		iface('java/util/function/IntUnaryOperator', []),
		iface('java/util/function/IntBinaryOperator', []),
		iface('java/util/function/IntPredicate', []),
		iface('java/util/function/IntSupplier', []),
		iface('java/util/function/IntFunction', []),
		iface('java/util/function/IntConsumer', []),
		iface('java/util/function/ToIntFunction', []),
		iface('java/util/function/ToLongFunction', []),
		iface('java/util/function/ToDoubleFunction', []),
		iface('java/util/function/DoubleUnaryOperator', []),
		iface('java/util/function/LongUnaryOperator', []),
		iface('java/util/function/BiConsumer', []),
		iface('java/util/function/BiPredicate', []),
		iface('java/util/function/BooleanSupplier', []),
		cls('java/lang/Object', ''),
		cls_with('java/lang/String', 'java/lang/Object', [f('value', '[C')], ['java/lang/CharSequence', 'java/lang/Comparable', 'java/io/Serializable']),
		cls('java/lang/StringBuilder', 'java/lang/Object'),
		cls('java/lang/StringBuffer', 'java/lang/Object'),
		cls_with('java/lang/Throwable', 'java/lang/Object', [f('detailMessage', 'Ljava/lang/String;'), f('cause', 'Ljava/lang/Throwable;')], []),
		cls('java/lang/Exception', 'java/lang/Throwable'),
		cls('java/lang/Error', 'java/lang/Throwable'),
		cls('java/lang/RuntimeException', 'java/lang/Exception'),
		cls('java/lang/NullPointerException', 'java/lang/RuntimeException'),
		cls('java/lang/ArithmeticException', 'java/lang/RuntimeException'),
		cls('java/lang/ClassCastException', 'java/lang/RuntimeException'),
		cls('java/lang/ArrayStoreException', 'java/lang/RuntimeException'),
		cls('java/lang/IllegalArgumentException', 'java/lang/RuntimeException'),
		cls('java/lang/NumberFormatException', 'java/lang/IllegalArgumentException'),
		cls('java/lang/IllegalStateException', 'java/lang/RuntimeException'),
		cls('java/lang/UnsupportedOperationException', 'java/lang/RuntimeException'),
		cls('java/lang/IndexOutOfBoundsException', 'java/lang/RuntimeException'),
		cls('java/lang/ArrayIndexOutOfBoundsException', 'java/lang/IndexOutOfBoundsException'),
		cls('java/lang/StringIndexOutOfBoundsException', 'java/lang/IndexOutOfBoundsException'),
		cls('java/lang/NegativeArraySizeException', 'java/lang/RuntimeException'),
		cls('java/util/NoSuchElementException', 'java/lang/RuntimeException'),
		cls('java/util/ConcurrentModificationException', 'java/lang/RuntimeException'),
		cls('java/lang/InterruptedException', 'java/lang/Exception'),
		cls('java/lang/CloneNotSupportedException', 'java/lang/Exception'),
		cls('java/lang/IllegalMonitorStateException', 'java/lang/RuntimeException'),
		cls('java/lang/IllegalThreadStateException', 'java/lang/IllegalArgumentException'),
		cls('java/lang/InstantiationException', 'java/lang/ReflectiveOperationException'),
		cls('java/lang/IllegalAccessException', 'java/lang/ReflectiveOperationException'),
		cls('java/lang/ReflectiveOperationException', 'java/lang/Exception'),
		cls('java/lang/ClassNotFoundException', 'java/lang/ReflectiveOperationException'),
		cls('java/io/IOException', 'java/lang/Exception'),
		cls('java/lang/StackOverflowError', 'java/lang/VirtualMachineError'),
		cls('java/lang/OutOfMemoryError', 'java/lang/VirtualMachineError'),
		cls('java/lang/VirtualMachineError', 'java/lang/Error'),
		cls('java/lang/AssertionError', 'java/lang/Error'),
		cls('java/lang/InstantiationError', 'java/lang/LinkageError'),
		cls('java/lang/LinkageError', 'java/lang/Error'),
		cls_with('java/lang/Enum', 'java/lang/Object', [f('name', 'Ljava/lang/String;'), f('ordinal', 'I')], ['java/lang/Comparable', 'java/io/Serializable']),
		cls_with('java/lang/Number', 'java/lang/Object', [], []),
		cls_with('java/lang/Integer', 'java/lang/Number', [f('value', 'I')], ['java/lang/Comparable']),
		cls_with('java/lang/Long', 'java/lang/Number', [f('value', 'J')], ['java/lang/Comparable']),
		cls_with('java/lang/Short', 'java/lang/Number', [f('value', 'S')], ['java/lang/Comparable']),
		cls_with('java/lang/Byte', 'java/lang/Number', [f('value', 'B')], ['java/lang/Comparable']),
		cls_with('java/lang/Float', 'java/lang/Number', [f('value', 'F')], ['java/lang/Comparable']),
		cls_with('java/lang/Double', 'java/lang/Number', [f('value', 'D')], ['java/lang/Comparable']),
		cls_with('java/lang/Boolean', 'java/lang/Number', [f('value', 'Z')], ['java/lang/Comparable']),
		cls_with('java/lang/Character', 'java/lang/Number', [f('value', 'C')], ['java/lang/Comparable']),
		cls_with('java/lang/Math', 'java/lang/Object', [], []),
		cls_with('java/lang/StrictMath', 'java/lang/Object', [], []),
		cls_with('java/lang/System', 'java/lang/Object', [sf('out', 'Ljava/io/PrintStream;'), sf('err', 'Ljava/io/PrintStream;'), sf('in', 'Ljava/io/InputStream;')], []),
		cls_with('java/io/PrintStream', 'java/lang/Object', [], []),
		cls_with('java/io/InputStream', 'java/lang/Object', [], []),
		cls_with('java/lang/Thread', 'java/lang/Object', [f('name', 'Ljava/lang/String;')], ['java/lang/Runnable']),
		cls_with('java/util/Objects', 'java/lang/Object', [], []),
		cls_with('java/util/ArrayList', 'java/lang/Object', [], ['java/util/List', 'java/lang/Cloneable', 'java/io/Serializable']),
		cls_with('java/util/HashMap', 'java/lang/Object', [], ['java/util/Map']),
		cls_with('java/util/HashSet', 'java/lang/Object', [], ['java/util/Set']),
		cls_with('java/util/LinkedHashMap', 'java/util/HashMap', [], ['java/util/Map']),
		cls_with('java/util/LinkedHashSet', 'java/util/HashSet', [], ['java/util/Set']),
		cls_with('java/util/Arrays', 'java/lang/Object', [], []),
		cls_with('java/util/Collections', 'java/lang/Object', [], []),
		cls_with('java/util/Locale', 'java/lang/Object', [sf('ROOT', 'Ljava/util/Locale;'), sf('ENGLISH', 'Ljava/util/Locale;'), sf('US', 'Ljava/util/Locale;')], []),
		cls('java/lang/invoke/MethodHandles', 'java/lang/Object'),
		cls('java/lang/invoke/MethodHandles$Lookup', 'java/lang/Object'),
		cls('java/lang/invoke/MethodType', 'java/lang/Object'),
		cls('java/lang/invoke/MethodHandle', 'java/lang/Object'),
	]
}

fn cls_with(name string, super_c string, fields []FieldInfo, ifaces []string) SynthSpec {
	return SynthSpec{ name: name, super_c: super_c, ifaces: ifaces, fields: fields }
}

fn synth_class_set() map[string]string {
	mut m := map[string]string{}
	for s in synth_specs() {
		m[s.name] = s.super_c
	}
	return m
}

fn (mut vm Vm) known_synth_class(name string) bool {
	return name in vm.synth_classes
}

// synth_runtime_class builds (once) the runtime class for a synthesized JDK
// type and registers it in vm.classes.
pub fn (mut vm Vm) synth_runtime_class(name string) !&RuntimeClass {
	vm.classes_sync.rlock()
	if rc := vm.classes[name] {
		vm.classes_sync.runlock()
		return rc
	}
	vm.classes_sync.runlock()
	mut spec := ?SynthSpec(none)
	for s in synth_specs() {
		if s.name == name {
			spec = s
			break
		}
	}
	if sp := spec {
		// fall through to spec-based build below
		return vm.build_synth_spec(sp)
	}
	// dynamically registered synth classes (collections iterators etc.)
	if fields := vm.synth_fields[name] {
		super_c := vm.synth_classes[name] or { 'java/lang/Object' }
		mut jc := JavaClass{ name: name, super_name: super_c, major: 61, synthetic: true }
		jc.access = acc_public | acc_super
		for fd in fields {
			jc.fields << FieldInfo{ access: acc_public, name: fd.name, descriptor: fd.desc, kind: field_descriptor_kind(fd.desc) or { ValueKind.reference } }
		}
		rc := vm.build_runtime_class(mut jc)!
		vm.classes_sync.lock()
		defer {
			vm.classes_sync.unlock()
		}
		if existing := vm.classes[name] {
			return existing
		}
		vm.classes[name] = rc
		return rc
	}
	return VmError{ kind: .linkage, message: 'class not found: ${name}', offset: -1 }
}

fn (mut vm Vm) build_synth_spec(sp SynthSpec) !&RuntimeClass {
	mut jc := JavaClass{ name: sp.name, super_name: sp.super_c, major: 61, synthetic: true }
	if sp.is_iface {
		jc.access = acc_public | acc_interface | acc_abstract
	} else {
		jc.access = acc_public | acc_super
	}
	jc.fields = sp.fields.clone()
	jc.interfaces = sp.ifaces.clone()
	rc := vm.build_runtime_class(mut jc)!
	vm.classes_sync.lock()
	defer {
		vm.classes_sync.unlock()
	}
	if existing := vm.classes[sp.name] {
		return existing
	}
	vm.classes[sp.name] = rc
	return rc
}

// --------------------------------------------------------------------------
// Slot helpers
// --------------------------------------------------------------------------

fn (mut vm Vm) inst_slot(rc &RuntimeClass, r ObjectRef, key string) !JavaValue {
	o := vm.heap(r)!
	s := rc.field_slot[key] or {
		return VmError{ kind: .runtime, message: 'field ${key} missing on ${rc.name}', offset: -1 }
	}
	return o.slots[s]
}

fn (mut vm Vm) set_inst_slot(rc &RuntimeClass, r ObjectRef, key string, v JavaValue) ! {
	mut o := vm.heap(r)!
	s := rc.field_slot[key] or {
		return VmError{ kind: .runtime, message: 'field ${key} missing on ${rc.name}', offset: -1 }
	}
	o.slots[s] = v
}

fn (mut vm Vm) reg(class_name string, method string, desc string, f NativeFn) {
	vm.register_native(class_name, method, desc, f)
}

// unbox returns the wrapped primitive of a boxed value (Integer/Double/...)
// or the reference itself for non-box objects.
pub fn (mut vm Vm) unbox(r ObjectRef) !JavaValue {
	o := vm.heap(r)!
	if o.kind == .instance && o.slots.len == 1 {
		return o.slots[0]
	}
	return reference_value(r)
}

// --------------------------------------------------------------------------
// Value-to-Java-string and hash helpers (shared with indy + collections)
// --------------------------------------------------------------------------

pub fn (mut vm Vm) java_tostring_value(r ObjectRef, mut ts &ThreadState) !string {
	o := vm.heap(r)!
	if o.kind == .string {
		return units_to_string(o.units)
	}
	if o.kind == .class_mirror {
		return class_dotted(o.mirror_of)
	}
	r2 := vm.invoke_virtual_dispatch(r, o.class_name, 'toString', '()Ljava/lang/String;', [], mut ts) or {
		return '${o.class_name}@${r.id:x}'
	}
	if is_null(r2) {
		return 'null'
	}
	return vm.string_of_ref(r2.ref)
}

pub fn (mut vm Vm) java_hash_value(desc string, v JavaValue, mut ts &ThreadState) !i64 {
	if v.kind == .reference {
		if is_null(v) {
			return 0
		}
		o := vm.heap(v.ref)!
		r2 := vm.invoke_virtual_dispatch(v.ref, o.class_name, 'hashCode', '()I', [], mut ts) or {
			return jint(v.ref.id)
		}
		return r2.i
	}
	match desc[0] {
		`J` { return jint(v.i ^ i64(u32(u64(v.i) >> 32))) }
		`F` { return jint(i64(math.f32_bits(f32(v.f)))) }
		`D` { return jint(i64(u64(math.f64_bits(v.f)) ^ u32(u64(math.f64_bits(v.f)) >> 32))) }
		else { return jint(v.i) }
	}
}

pub fn (mut vm Vm) component_equals(desc string, a JavaValue, b JavaValue, mut ts &ThreadState) !bool {
	if a.kind == .reference {
		if a.ref.id == 0 && b.ref.id == 0 {
			return true
		}
		if a.ref.id == 0 || b.ref.id == 0 {
			return false
		}
		if a.ref.id == b.ref.id {
			return true
		}
		o := vm.heap(a.ref)!
		r := vm.invoke_virtual_dispatch(a.ref, o.class_name, 'equals', '(Ljava/lang/Object;)Z', [b], mut ts) or {
			return a.ref.id == b.ref.id
		}
		return r.i != 0
	}
	match desc[0] {
		`F` {
			ba := math.f32_bits(f32(a.f))
			bb := math.f32_bits(f32(b.f))
			return ba == bb
		}
		`D` {
			ba := math.f64_bits(a.f)
			bb := math.f64_bits(b.f)
			return ba == bb
		}
		else { return a.i == b.i }
	}
}

fn class_dotted(name string) string {
	return name.replace('/', '.')
}

// --------------------------------------------------------------------------
// Registration
// --------------------------------------------------------------------------

pub fn (mut vm Vm) register_builtins_core() ! {
	vm.register_object_natives()
	vm.register_class_natives()
	vm.register_throwable_natives()
	vm.register_math_natives()
	vm.register_wrapper_natives()!
	vm.register_system_natives()
	vm.register_thread_natives()!
	vm.register_enum_natives()
	vm.register_hooks()!
}

fn (mut vm Vm) register_object_natives() {
	vm.reg('java/lang/Object', '<init>', '()V', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return void_value()
	})
	vm.reg('java/lang/Object', 'getClass', '()Ljava/lang/Class;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		return reference_value(vm.class_mirror(o.class_name)!)
	})
	vm.reg('java/lang/Object', 'hashCode', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return int_value_i64(jint(ctx.receiver.id))
	})
	vm.reg('java/lang/Object', 'equals', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(args[0].ref.id == ctx.receiver.id)
	})
	vm.reg('java/lang/Object', 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		name := simple_name(o.class_name).replace('/', '.')
		units := string_to_units('${name}@${jint(ctx.receiver.id):x}')
		return reference_value(vm.alloc_string_uninterned(units)!)
	})
	vm.reg('java/lang/Object', 'clone', '()Ljava/lang/Object;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		r := ctx.receiver
		o := vm.heap(r)!
		rc := vm.resolve_class(o.class_name)!
		cloneable := vm.rc_is_instance(rc, 'java/lang/Cloneable')
		if !cloneable {
			return vm.throw_java(mut ctx.thread, 'java/lang/CloneNotSupportedException', simple_name(o.class_name))
		}
		nref := vm.alloc_instance(o.class_name, o.slots.len)!
		mut no := vm.heap(nref)!
		no.slots = o.slots.clone()
		no.units = o.units.clone()
		no.arr = o.arr.clone()
		return reference_value(nref)
	})
	// Object.wait / notify
	vm.reg('java/lang/Object', 'wait', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		vm.monitor_wait(ctx.receiver, mut ctx.thread, 0) or { return err }
		return void_value()
	})
	vm.reg('java/lang/Object', 'wait', '(J)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		vm.monitor_wait(ctx.receiver, mut ctx.thread, args[0].i) or { return err }
		return void_value()
	})
	vm.reg('java/lang/Object', 'wait', '(JI)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		mut ms := args[0].i
		if args[1].i > 0 {
			// nanos: round up to one extra ms when nonzero
			ms += if args[1].i > 0 { 1 } else { 0 }
		}
		vm.monitor_wait(ctx.receiver, mut ctx.thread, ms) or { return err }
		return void_value()
	})
	vm.reg('java/lang/Object', 'notify', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		vm.monitor_notify(ctx.receiver, mut ctx.thread, false) or { return err }
		return void_value()
	})
	vm.reg('java/lang/Object', 'notifyAll', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		vm.monitor_notify(ctx.receiver, mut ctx.thread, true) or { return err }
		return void_value()
	})
}

fn (mut vm Vm) class_mirror(name string) !ObjectRef {
	rc := vm.resolve_class(name)!
	return rc.mirror
}

fn (mut vm Vm) register_class_natives() {
	// Class natives operate on java/lang/Class mirror instances
	vm.reg('java/lang/Class', 'getName', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		units := string_to_units(class_dotted(o.mirror_of))
		return reference_value(vm.alloc_string_uninterned(units)!)
	})
	vm.reg('java/lang/Class', 'getSimpleName', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		units := string_to_units(simple_name(o.mirror_of))
		return reference_value(vm.alloc_string_uninterned(units)!)
	})
	vm.reg('java/lang/Class', 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		mn := o.mirror_of
		rc := vm.resolve_class(mn)!
		prefix := if rc.is_interface { 'interface ' } else { 'class ' }
		units := string_to_units('${prefix}${class_dotted(mn)}')
		return reference_value(vm.alloc_string_uninterned(units)!)
	})
	vm.reg('java/lang/Class', 'getSuperclass', '()Ljava/lang/Class;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		rc := vm.resolve_class(o.mirror_of)!
		if s := rc.superc {
			return reference_value(s.mirror)
		}
		return null_value()
	})
	vm.reg('java/lang/Class', 'isArray', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		return bool_value(o.mirror_of.starts_with('['))
	})
	vm.reg('java/lang/Class', 'isInterface', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		rc := vm.resolve_class(o.mirror_of)!
		return bool_value(rc.is_interface)
	})
	vm.reg('java/lang/Class', 'isInstance', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			return bool_value(false)
		}
		o := vm.heap(ctx.receiver)!
		return bool_value(vm.ref_is_instance(args[0].ref, o.mirror_of)!)
	})
	vm.reg('java/lang/Class', 'getComponentType', '()Ljava/lang/Class;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		if !o.mirror_of.starts_with('[') {
			return null_value()
		}
		elem := array_element_descriptor(o.mirror_of)!
		if elem[0] == `L` {
			return reference_value(vm.class_mirror(descriptor_internal_name(elem))!)
		}
		if elem[0] == `[` {
			return reference_value(vm.class_mirror(elem)!)
		}
		// primitive component: mirror named 'int' etc. is not resolvable —
		// allocate a bare mirror object
		return reference_value(vm.alloc_class_mirror(elem)!)
	})
	vm.reg('java/lang/Class', 'desiredAssertionStatus', '()Z', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return bool_value(false)
	})
}

fn (mut vm Vm) register_throwable_natives() {
	throw_init_descs := ['()V', '(Ljava/lang/String;)V', '(Ljava/lang/String;Ljava/lang/Throwable;)V', '(Ljava/lang/Throwable;)V']
	for d in throw_init_descs {
		vm.reg('java/lang/Throwable', '<init>', d, fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			rc := vm.resolve_class('java/lang/Throwable')!
			if args.len > 0 && args[0].kind == .reference && !is_null(args[0]) {
				vm.set_inst_slot(rc, ctx.receiver, 'detailMessage:Ljava/lang/String;', args[0])!
			}
			if args.len == 2 {
				vm.set_inst_slot(rc, ctx.receiver, 'cause:Ljava/lang/Throwable;', args[1])!
			}
			if args.len == 1 && args[0].kind == .reference {
				vm.set_inst_slot(rc, ctx.receiver, 'cause:Ljava/lang/Throwable;', null_value())!
			}
			mut o := vm.heap(ctx.receiver)!
			if o.trace == none {
				o.trace = vm.capture_trace(ctx.thread)
			}
			return void_value()
		})
	}
	vm.reg('java/lang/Throwable', 'getMessage', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Throwable')!
		v := vm.inst_slot(rc, ctx.receiver, 'detailMessage:Ljava/lang/String;') or { return null_value() }
		if is_null(v) {
			return null_value()
		}
		return v
	})
	vm.reg('java/lang/Throwable', 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		name := class_dotted(o.class_name)
		rc := vm.resolve_class('java/lang/Throwable')!
		mut s := name
		v := vm.inst_slot(rc, ctx.receiver, 'detailMessage:Ljava/lang/String;') or { null_value() }
		if !is_null(v) {
			s = '${s}: ${vm.string_of_ref(v.ref)!}'
		}
		return reference_value(vm.alloc_string_uninterned(string_to_units(s))!)
	})
	vm.reg('java/lang/Throwable', 'getLocalizedMessage', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		nf := vm.natives['java/lang/Throwable.getMessage()Ljava/lang/String;'] or { return null_value() }
		return nf(mut vm, mut ctx, args) or { return null_value() }
	})
	vm.reg('java/lang/Throwable', 'fillInStackTrace', '()Ljava/lang/Throwable;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		mut o := vm.heap(ctx.receiver)!
		o.trace = vm.capture_trace(ctx.thread)
		return reference_value(ctx.receiver)
	})
	vm.reg('java/lang/Throwable', 'getStackTrace', '()[Ljava/lang/StackTraceElement;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		o := vm.heap(ctx.receiver)!
		frames := o.trace or { []FrameSnapshot{} }
		arr := vm.alloc_array(.reference, 'Ljava/lang/StackTraceElement;', frames.len)!
		mut ao := vm.heap(arr)!
		for i, fr in frames {
			units := string_to_units('${class_dotted(fr.class)}.${fr.method}(${fr.line})')
			ao.arr[i] = reference_value(vm.alloc_string_uninterned(units)!)
		}
		return reference_value(arr)
	})
	vm.reg('java/lang/Throwable', 'getCause', '()Ljava/lang/Throwable;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Throwable')!
		v := vm.inst_slot(rc, ctx.receiver, 'cause:Ljava/lang/Throwable;') or { return null_value() }
		return v
	})
}

// --------------------------------------------------------------------------
// Math
// --------------------------------------------------------------------------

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

fn (mut vm Vm) register_math_natives() {
	ones := ['sqrt', 'cbrt', 'exp', 'log', 'log10', 'sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'sinh', 'cosh', 'tanh', 'floor', 'ceil']
	for name in ones {
		nm := name
		desc := '(D)D'
		vm.reg('java/lang/Math', name, desc, fn [nm] (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			return double_value(math_fn_1(nm, args[0].f))
		})
		vm.reg('java/lang/StrictMath', name, desc, fn [nm] (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			return double_value(math_fn_1(nm, args[0].f))
		})
	}
	twos := ['pow', 'atan2', 'hypot']
	for name in twos {
		nm := name
		vm.reg('java/lang/Math', name, '(DD)D', fn [nm] (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			return double_value(math_fn_2(nm, args[0].f, args[1].f))
		})
		vm.reg('java/lang/StrictMath', name, '(DD)D', fn [nm] (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			return double_value(math_fn_2(nm, args[0].f, args[1].f))
		})
	}
	abs_d := fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return double_value(math.abs(args[0].f))
	}
	vm.reg('java/lang/Math', 'abs', '(D)D', abs_d)
	vm.reg('java/lang/StrictMath', 'abs', '(D)D', abs_d)
	vm.reg('java/lang/Math', 'abs', '(F)F', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return float_value(math.abs(f32(args[0].f)))
	})
	vm.reg('java/lang/StrictMath', 'abs', '(F)F', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return float_value(math.abs(f32(args[0].f)))
	})
	vm.reg('java/lang/Math', 'abs', '(I)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(jint(if args[0].i < 0 { -args[0].i } else { args[0].i }))
	})
	vm.reg('java/lang/Math', 'abs', '(J)J', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return long_value(if args[0].i < 0 { -args[0].i } else { args[0].i })
	})
	mm := ['max', 'min']
	for name in mm {
		is_max := name == 'max'
		vm.reg('java/lang/Math', name, '(II)I', fn [is_max] (mut _vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			return int_value_i64(if is_max { if args[0].i >= args[1].i { args[0].i } else { args[1].i } } else { if args[0].i <= args[1].i { args[0].i } else { args[1].i } })
		})
		vm.reg('java/lang/Math', name, '(JJ)J', fn [is_max] (mut _vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			return long_value(if is_max { if args[0].i >= args[1].i { args[0].i } else { args[1].i } } else { if args[0].i <= args[1].i { args[0].i } else { args[1].i } })
		})
		vm.reg('java/lang/Math', name, '(DD)D', fn [is_max] (mut _vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			a := args[0].f
			b := args[1].f
			if math.is_nan(a) || math.is_nan(b) {
				return double_value(math.inf(1) * 0.0)
			}
			return double_value(if is_max { math.max(a, b) } else { math.min(a, b) })
		})
		vm.reg('java/lang/Math', name, '(FF)F', fn [is_max] (mut _vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
			a := f32(args[0].f)
			b := f32(args[1].f)
			return float_value(if is_max { if a >= b { a } else { b } } else { if a <= b { a } else { b } })
		})
	}
	vm.reg('java/lang/Math', 'round', '(D)J', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		x := args[0].f
		if math.is_nan(x) {
			return long_value(0)
		}
		return long_value(float_to_java_long(x + 0.5))
	})
	vm.reg('java/lang/Math', 'round', '(F)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		x := f64(f32(args[0].f))
		if math.is_nan(x) {
			return int_value(0)
		}
		return int_value_i64(float_to_java_int(x + 0.5))
	})
	vm.reg('java/lang/Math', 'random', '()D', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return double_value(vm.java_random())
	})
	vm.reg('java/lang/Math', 'toIntExact', '(J)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		v := args[0].i
		if v > 2147483647 || v < -2147483648 {
			return VmError{ kind: .runtime, message: 'ArithmeticException overflow', offset: -1 }
		}
		return int_value_i64(v)
	})
	vm.reg('java/lang/Math', 'floorDiv', '(II)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if args[1].i == 0 {
			return vm.throw_java(mut ctx.thread, 'java/lang/ArithmeticException', '/ by zero')
		}
		mut q := jint(args[0].i / args[1].i)
		mut r := jint(args[0].i % args[1].i)
		if r != 0 && (r < 0) != (args[1].i < 0) {
			q = jint(q - 1)
		}
		return int_value_i64(q)
	})
	vm.reg('java/lang/Math', 'floorMod', '(II)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if args[1].i == 0 {
			return vm.throw_java(mut ctx.thread, 'java/lang/ArithmeticException', '/ by zero')
		}
		mut r := jint(args[0].i % args[1].i)
		if r != 0 && (r < 0) != (args[1].i < 0) {
			r = jint(r + args[1].i)
		}
		return int_value_i64(r)
	})
}

fn (mut vm Vm) java_random() f64 {
	vm.rand_state ^= vm.rand_state << 13
	vm.rand_state ^= vm.rand_state >> 7
	vm.rand_state ^= vm.rand_state << 17
	return f64(vm.rand_state >> 11) / 9007199254740992.0
}

// --------------------------------------------------------------------------
// Wrappers
// --------------------------------------------------------------------------

fn java_parse_int_checked(mut vm Vm, mut ts &ThreadState, s string, radix int, bits int, wrapper string) !i64 {
	if s.len == 0 {
		return vm.throw_java(mut ts, 'java/lang/NumberFormatException', 'For input string: "${s}"')
	}
	v := strconv.parse_int(s, radix, bits) or {
		return vm.throw_java(mut ts, 'java/lang/NumberFormatException', 'For input string: "${s}"')
	}
	return v
}

fn (mut vm Vm) register_wrapper_natives() ! {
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
		vm.reg(spec.cls, 'valueOf', box_desc, fn [cls] (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			ref := vm.alloc_instance(cls, 1)!
			mut o := vm.heap(ref)!
			o.slots[0] = args[0]
			return reference_value(ref)
		})
		wcls := spec.cls
			wprim := spec.value_desc
		vm.reg(spec.cls, spec.unbox, '()${spec.prim}', fn [wcls, wprim] (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			rc := vm.resolve_class(wcls)!
			return vm.inst_slot(rc, ctx.receiver, 'value:${wprim}')!
		})
		wcls2 := spec.cls
			wprim2 := spec.value_desc
			wpd := spec.prim
		vm.reg(spec.cls, 'toString', '()Ljava/lang/String;', fn [wcls2, wprim2, wpd] (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
			rc := vm.resolve_class(wcls2)!
			v := vm.inst_slot(rc, ctx.receiver, 'value:${wprim2}')!
			s := wrapper_value_string(wpd, v)
			return reference_value(vm.alloc_string_uninterned(string_to_units(s))!)
		})
	}
	// Number abstract methods on Number (delegate fails — wrappers implement)
	vm.reg('java/lang/Number', 'intValue', '()I', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return int_value(0)
	})
	// Integer specific
	vm.reg('java/lang/Integer', 'parseInt', '(Ljava/lang/String;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		v := java_parse_int_checked(mut vm, mut ctx.thread, s, 10, 32, 'Integer')!
		return int_value_i64(v)
	})
	vm.reg('java/lang/Integer', 'parseInt', '(Ljava/lang/String;I)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		v := java_parse_int_checked(mut vm, mut ctx.thread, s, int(args[1].i), 32, 'Integer')!
		return int_value_i64(v)
	})
	vm.reg('java/lang/Integer', 'toString', '(I)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return reference_value(vm.alloc_string_uninterned(string_to_units(args[0].i.str()))!)
	})
	vm.reg('java/lang/Integer', 'toString', '(II)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		s := strconv.format_int(args[0].i, int(args[1].i))
		return reference_value(vm.alloc_string_uninterned(string_to_units(s))!)
	})
	vm.reg('java/lang/Integer', 'toHexString', '(I)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		s := hex_str(u32(args[0].i))
		return reference_value(vm.alloc_string_uninterned(string_to_units(s))!)
	})
	vm.reg('java/lang/Integer', 'toBinaryString', '(I)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		s := binary_str(u32(args[0].i))
		return reference_value(vm.alloc_string_uninterned(string_to_units(s))!)
	})
	vm.reg('java/lang/Integer', 'toOctalString', '(I)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		s := oct_str(u32(args[0].i))
		return reference_value(vm.alloc_string_uninterned(string_to_units(s))!)
	})
	vm.reg('java/lang/Integer', 'compare', '(II)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(if args[0].i < args[1].i { -1 } else if args[0].i > args[1].i { 1 } else { 0 })
	})
	vm.reg('java/lang/Integer', 'compareTo', '(Ljava/lang/Object;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Integer')!
		a := vm.inst_slot(rc, ctx.receiver, 'value:I')!
		b := vm.inst_slot(rc, args[0].ref, 'value:I')!
		return int_value_i64(if a.i < b.i { -1 } else if a.i > b.i { 1 } else { 0 })
	})
	vm.reg('java/lang/Integer', 'max', '(II)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(if args[0].i >= args[1].i { args[0].i } else { args[1].i })
	})
	vm.reg('java/lang/Integer', 'min', '(II)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(if args[0].i <= args[1].i { args[0].i } else { args[1].i })
	})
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

fn wrapper_value_string(prim string, v JavaValue) string {
	match prim {
		'I' { return v.i.str() }
		'J' { return v.i.str() }
		'S', 'B' { return v.i.str() }
		'F' { return java_float_str(f32(v.f)) }
		'D' { return java_double_str(v.f) }
		'Z' { return if v.i != 0 { 'true' } else { 'false' } }
		'C' { return units_to_string([]u16{len: 1, init: u16(v.i)}) }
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

fn register_int_bitops(mut vm Vm) {
	vm.reg('java/lang/Integer', 'bitCount', '(I)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value(mbits.ones_count_32(u32(args[0].i)))
	})
	vm.reg('java/lang/Integer', 'numberOfLeadingZeros', '(I)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value(mbits.leading_zeros_32(u32(args[0].i)))
	})
	vm.reg('java/lang/Integer', 'numberOfTrailingZeros', '(I)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value(mbits.trailing_zeros_32(u32(args[0].i)))
	})
	vm.reg('java/lang/Integer', 'rotateLeft', '(II)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(jint(i64(mbits.rotate_left_32(u32(args[0].i), int(args[1].i & 31)))))
	})
	vm.reg('java/lang/Integer', 'rotateRight', '(II)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(jint(i64(mbits.rotate_left_32(u32(args[0].i), 32 - int(args[1].i & 31)))))
	})
	vm.reg('java/lang/Integer', 'reverse', '(I)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(jint(i64(mbits.reverse_32(u32(args[0].i)))))
	})
	vm.reg('java/lang/Integer', 'highestOneBit', '(I)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		x := u32(args[0].i)
		return int_value_i64(jint(i64(if x == 0 { 0 } else { u32(1) << (31 - mbits.leading_zeros_32(x)) })))
	})
	vm.reg('java/lang/Integer', 'lowestOneBit', '(I)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(jint(args[0].i & (-args[0].i)))
	})
}

fn register_long_natives(mut vm Vm) {
	vm.reg('java/lang/Long', 'parseLong', '(Ljava/lang/String;)J', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		v := java_parse_int_checked(mut vm, mut ctx.thread, s, 10, 64, 'Long')!
		return long_value(v)
	})
	vm.reg('java/lang/Long', 'parseLong', '(Ljava/lang/String;I)J', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		v := java_parse_int_checked(mut vm, mut ctx.thread, s, int(args[1].i), 64, 'Long')!
		return long_value(v)
	})
	vm.reg('java/lang/Long', 'toString', '(J)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return reference_value(vm.alloc_string_uninterned(string_to_units(args[0].i.str()))!)
	})
	vm.reg('java/lang/Long', 'compare', '(JJ)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(if args[0].i < args[1].i { -1 } else if args[0].i > args[1].i { 1 } else { 0 })
	})
	vm.reg('java/lang/Long', 'bitCount', '(J)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value(mbits.ones_count_64(u64(args[0].i)))
	})
	vm.reg('java/lang/Long', 'numberOfLeadingZeros', '(J)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value(mbits.leading_zeros_64(u64(args[0].i)))
	})
	vm.reg('java/lang/Long', 'numberOfTrailingZeros', '(J)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value(mbits.trailing_zeros_64(u64(args[0].i)))
	})
}

fn register_double_natives(mut vm Vm) {
	vm.reg('java/lang/Double', 'toString', '(D)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return reference_value(vm.alloc_string_uninterned(string_to_units(java_double_str(args[0].f)))!)
	})
	vm.reg('java/lang/Double', 'isNaN', '(D)Z', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(math.is_nan(args[0].f))
	})
	vm.reg('java/lang/Double', 'isInfinite', '(D)Z', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(math.is_inf(args[0].f, 1) || math.is_inf(args[0].f, -1))
	})
	vm.reg('java/lang/Double', 'compare', '(DD)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		ba := math.f64_bits(args[0].f)
		bb := math.f64_bits(args[1].f)
		return int_value_i64(if ba < bb { -1 } else if ba > bb { 1 } else { 0 })
	})
	vm.reg('java/lang/Double', 'doubleToLongBits', '(D)J', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return long_value(i64(math.f64_bits(args[0].f)))
	})
	vm.reg('java/lang/Double', 'doubleToRawLongBits', '(D)J', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return long_value(i64(math.f64_bits(args[0].f)))
	})
	vm.reg('java/lang/Double', 'longBitsToDouble', '(J)D', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return double_value(math.f64_from_bits(u64(args[0].i)))
	})
	vm.reg('java/lang/Double', 'valueOf', '(D)Ljava/lang/Double;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		return alloc_box(mut vm, 'java/lang/Double', args[0])
	})
	vm.reg('java/lang/Double', 'parseDouble', '(Ljava/lang/String;)D', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		return double_value(java_parse_double(mut vm, mut ctx.thread, s)!)
	})
}

fn register_float_natives(mut vm Vm) {
	vm.reg('java/lang/Float', 'toString', '(F)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return reference_value(vm.alloc_string_uninterned(string_to_units(java_float_str(f32(args[0].f))))!)
	})
	vm.reg('java/lang/Float', 'isNaN', '(F)Z', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(math.is_nan(f64(f32(args[0].f))))
	})
	vm.reg('java/lang/Float', 'floatToIntBits', '(F)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return int_value_i64(jint(i64(math.f32_bits(f32(args[0].f)))))
	})
	vm.reg('java/lang/Float', 'intBitsToFloat', '(I)F', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return float_value(math.f32_from_bits(u32(args[0].i)))
	})
	vm.reg('java/lang/Float', 'valueOf', '(F)Ljava/lang/Float;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		return alloc_box(mut vm, 'java/lang/Float', args[0])
	})
	vm.reg('java/lang/Float', 'parseFloat', '(Ljava/lang/String;)F', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		return float_value(f32(java_parse_double(mut vm, mut ctx.thread, s)!))
	})
}

fn register_boolean_natives(mut vm Vm) {
	vm.reg('java/lang/Boolean', 'parseBoolean', '(Ljava/lang/String;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			return bool_value(false)
		}
		s := vm.string_of_ref(args[0].ref)!
		return bool_value(s == 'true')
	})
	vm.reg('java/lang/Boolean', 'valueOf', '(Z)Ljava/lang/Boolean;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		return alloc_box(mut vm, 'java/lang/Boolean', args[0])
	})
	vm.reg('java/lang/Boolean', 'toString', '(Z)Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return reference_value(vm.alloc_string_uninterned(string_to_units(if args[0].i != 0 { 'true' } else { 'false' }))!)
	})
}

fn register_character_natives(mut vm Vm) {
	vm.reg('java/lang/Character', 'valueOf', '(C)Ljava/lang/Character;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		return alloc_box(mut vm, 'java/lang/Character', args[0])
	})
	vm.reg('java/lang/Character', 'isDigit', '(C)Z', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(args[0].i >= `0` && args[0].i <= `9`)
	})
	vm.reg('java/lang/Character', 'isLetter', '(C)Z', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		c := u8(args[0].i)
		return bool_value((c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`))
	})
	vm.reg('java/lang/Character', 'isWhitespace', '(C)Z', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		c := args[0].i
		return bool_value(c == ` ` || c == `\t` || c == `\n` || c == `\r` || c == `\x0C`)
	})
	vm.reg('java/lang/Character', 'isUpperCase', '(C)Z', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(args[0].i >= `A` && args[0].i <= `Z`)
	})
	vm.reg('java/lang/Character', 'isLowerCase', '(C)Z', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(args[0].i >= `a` && args[0].i <= `z`)
	})
	vm.reg('java/lang/Character', 'toUpperCase', '(C)C', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		c := args[0].i
		return char_value(u16(if c >= `a` && c <= `z` { c - 32 } else { c }))
	})
	vm.reg('java/lang/Character', 'toLowerCase', '(C)C', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		c := args[0].i
		return char_value(u16(if c >= `A` && c <= `Z` { c + 32 } else { c }))
	})
	vm.reg('java/lang/Character', 'getNumericValue', '(C)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		c := args[0].i
		if c >= `0` && c <= `9` {
			return int_value_i64(c - `0`)
		}
		if c >= `a` && c <= `z` {
			return int_value_i64(c - `a` + 10)
		}
		if c >= `A` && c <= `Z` {
			return int_value_i64(c - `A` + 10)
		}
		return int_value(-1)
	})
	vm.reg('java/lang/Character', 'digit', '(CI)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		c := args[0].i
		radix := args[1].i
		v := if c >= `0` && c <= `9` { c - `0` } else if c >= `a` && c <= `z` { c - `a` + 10 } else if c >= `A` && c <= `Z` { c - `A` + 10 } else { -1 }
		if v < 0 || v >= radix {
			return int_value(-1)
		}
		return int_value_i64(v)
	})
	vm.reg('java/lang/Character', 'forDigit', '(II)C', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		v := args[0].i
		radix := args[1].i
		if radix < 2 || radix > 36 || v < 0 || v >= radix {
			return char_value(u16(0))
		}
		c := if v < 10 { `0` + v } else { `a` + v - 10 }
		return char_value(u16(c))
	})
}

fn alloc_box(mut vm Vm, cls string, v JavaValue) !JavaValue {
	ref := vm.alloc_instance(cls, 1)!
	mut o := vm.heap(ref)!
	o.slots[0] = v
	return reference_value(ref)
}

fn java_parse_double(mut vm Vm, mut ts &ThreadState, s string) !f64 {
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

fn register_parse_helpers(mut vm Vm) {
	vm.reg('java/lang/Short', 'parseShort', '(Ljava/lang/String;)S', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		v := java_parse_int_checked(mut vm, mut ctx.thread, s, 10, 16, 'Short')!
		return short_value(i16(v))
	})
	vm.reg('java/lang/Byte', 'parseByte', '(Ljava/lang/String;)B', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		v := java_parse_int_checked(mut vm, mut ctx.thread, s, 10, 8, 'Byte')!
		return byte_value(i8(v))
	})
}

// --------------------------------------------------------------------------
// System
// --------------------------------------------------------------------------

fn (mut vm Vm) register_system_natives() {
	vm.reg('java/lang/System', 'arraycopy', '(Ljava/lang/Object;ILjava/lang/Object;II)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		vm.system_arraycopy(mut ctx.thread, args[0], args[1].i, args[2], args[3].i, args[4].i) or { return err }
		return void_value()
	})
	vm.reg('java/lang/System', 'identityHashCode', '(Ljava/lang/Object;)I', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		if is_null(args[0]) {
			return int_value(0)
		}
		return int_value_i64(jint(args[0].ref.id))
	})
	vm.reg('java/lang/System', 'currentTimeMillis', '()J', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return long_value(time.now().unix_milli())
	})
	vm.reg('java/lang/System', 'nanoTime', '()J', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return long_value(vm.stopwatch.elapsed().nanoseconds())
	})
	vm.reg('java/lang/System', 'exit', '(I)V', fn (mut vm Vm, mut _ctx NativeContext, args []JavaValue) !JavaValue {
		vm.system_exit(int(args[0].i))
		return VmError{ kind: .exit, message: 'System.exit(${args[0].i})', exit_code: int(args[0].i), offset: -1 }
	})
	vm.reg('java/lang/System', 'lineSeparator', '()Ljava/lang/String;', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return reference_value(vm.alloc_string_uninterned(string_to_units('\n'))!)
	})
	vm.reg('java/lang/System', 'getProperty', '(Ljava/lang/String;)Ljava/lang/String;', fn (vm &Vm, _ctx &NativeContext, args []JavaValue) !JavaValue {
		s := vm.string_of_ref(args[0].ref)!
		if s == 'line.separator' {
			return reference_value(vm.alloc_string_uninterned(string_to_units('\n'))!)
		}
		return null_value()
	})
	vm.reg('java/lang/System', 'gc', '()V', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return void_value()
	})
	register_printstream(mut vm)
}

fn vm_print_line(mut vm Vm, mut ctx NativeContext, args []JavaValue, newline bool) !JavaValue {
	mut s := ''
	if args.len == 1 {
		s = print_arg_string(vm, ctx, args[0])!
	}
	if newline {
		s = '${s}
'
	}
	vm.write_stdout(s)
	return void_value()
}

fn register_printstream(mut vm Vm) {
	// println/print overloads route through one formatter
	print_descs := ['()V', '(Ljava/lang/String;)V', '(I)V', '(J)V', '(Z)V', '(C)V', '(F)V', '(D)V', '([C)V', '(Ljava/lang/Object;)V']
	for d in print_descs {
		dd := d
		vm.reg('java/io/PrintStream', 'println', dd, fn [dd] (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			_ = dd
			return vm_print_line(mut vm, mut ctx, args, true)!
		})
		if dd != '()V' {
			vm.reg('java/io/PrintStream', 'print', dd, fn [dd] (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
				_ = dd
				return vm_print_line(mut vm, mut ctx, args, false)!
			})
		}
	}
	vm.reg('java/io/PrintStream', 'flush', '()V', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return void_value()
	})
	vm.reg('java/io/PrintStream', 'printf', '(Ljava/lang/String;[Ljava/lang/Object;)Ljava/io/PrintStream;', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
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
			mut o := vm.heap(v.ref)!
			if o.kind == .string {
				return units_to_string(o.units)
			}
			return vm.java_tostring_value(v.ref, mut ts)!
		}
		mut ts := ctx.thread
		s := java_format(fmt_s, jargs, conv, mut vm, mut ts) or { return err }
		vm.write_stdout(s)
		return reference_value(ctx.receiver)
	})
}

fn print_arg_string(vm &Vm, ctx &NativeContext, v JavaValue) !string {
	if v.kind == .reference && v.ref.id == 0 {
		return 'null'
	}
	if v.kind == .reference {
		o := vm.heap(v.ref)!
		if o.kind == .string {
			return units_to_string(o.units)
		}
		if o.kind == .array {
			return vm.array_to_string(v.ref)!
		}
		return vm.java_tostring_value(v.ref, mut ctx.thread)!
	}
	match v.kind {
		.int, .byte, .short, .long { return v.i.str() }
		.boolean { return if v.i != 0 { 'true' } else { 'false' } }
		.char { return units_to_string([]u16{len: 1, init: u16(v.i)}) }
		.float { return java_float_str(f32(v.f)) }
		.double { return java_double_str(v.f) }
		else { return '' }
	}
}

pub fn (mut vm Vm) array_to_string(r ObjectRef) !string {
	o := vm.heap(r)!
	elem_desc := o.elem_desc
	mut units := []u16{}
	units << string_to_units('[')
	for i, v in o.arr {
		if i > 0 {
			units << string_to_units(', ')
		}
		if is_null(v) {
			units << string_to_units('null')
		} else if v.kind == .reference {
			eo := vm.heap(v.ref)!
			if eo.kind == .array {
				units << string_to_units(array_desc_name(eo.class_name, elem_desc))
			} else if eo.kind == .string {
				units << string_to_units('"${units_to_string(eo.units)}"')
			} else {
				units << string_to_units(eo.class_name)
			}
		} else {
			units << string_to_units(wrapper_value_string(elem_desc, v))
		}
	}
	units << string_to_units(']')
	return units_to_string(units)
}

fn array_desc_name(cls string, _elem string) string {
	return cls
}

// system_arraycopy with overlap handling and type checks.
fn (mut vm Vm) system_arraycopy(mut ts &ThreadState, src JavaValue, src_pos i64, dst JavaValue, dst_pos i64, len i64) ! {
	if is_null(src) || is_null(dst) {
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
			if !is_null(v) && !vm.ref_is_instance(v.ref, dobj.elem_desc)! {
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

fn (mut vm Vm) register_thread_natives() ! {
	vm.reg('java/lang/Thread', 'currentThread', '()Ljava/lang/Thread;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return reference_value(ctx.thread.thread_ref)
	})
	thread_init_descs := ['()V', '(Ljava/lang/Runnable;)V', '(Ljava/lang/Runnable;Ljava/lang/String;)V', '(Ljava/lang/String;)V', '(Ljava/lang/ThreadGroup;Ljava/lang/Runnable;)V', '(Ljava/lang/ThreadGroup;Ljava/lang/Runnable;Ljava/lang/String;J)V']
	for d in thread_init_descs {
		vm.reg('java/lang/Thread', '<init>', d, fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
			mut ts := ?&ThreadState(none)
			if existing := vm.thread_state_of_mut(ctx.receiver) {
				ts = existing
			} else {
				created := vm.new_thread_state(ctx.receiver) or { return err }
				ts = created
			}
			if mut state := ts {
				for a in args {
					if !is_null(a) {
						ao := vm.heap(a.ref) or { continue }
						if ao.kind == .instance && ao.class_name == 'java/lang/Runnable' {
							state.runnable = a.ref
						}
					}
				}
			}
			return void_value()
		})
	}
	vm.reg('java/lang/Thread', 'start', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		if mut ts := vm.thread_state_of_mut(ctx.receiver) {
			vm.thread_start(mut ts) or { return err }
		}
		return void_value()
	})
	vm.reg('java/lang/Thread', 'run', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		if mut ts := vm.thread_state_of_mut(ctx.receiver) {
			if ts.runnable.id != 0 {
				o := vm.heap(ts.runnable)!
				vm.invoke_instance_by_name(o.class_name, 'run', '()V', ts.runnable, [], mut ctx.thread)!
				return void_value()
			}
		}
		return void_value()
	})
	vm.reg('java/lang/Thread', 'sleep', '(J)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		vm.thread_sleep(mut ctx.thread, args[0].i) or { return err }
		return void_value()
	})
	vm.reg('java/lang/Thread', 'join', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		vm.thread_join(mut ctx.thread, ctx.receiver, -1) or { return err }
		return void_value()
	})
	vm.reg('java/lang/Thread', 'join', '(J)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		vm.thread_join(mut ctx.thread, ctx.receiver, args[0].i) or { return err }
		return void_value()
	})
	vm.reg('java/lang/Thread', 'isAlive', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		if mut ts := vm.thread_state_of_mut(ctx.receiver) {
			return bool_value(ts.started && !ts.terminated)
		}
		return bool_value(false)
	})
	vm.reg('java/lang/Thread', 'interrupt', '()V', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		if mut ts := vm.thread_state_of_mut(ctx.receiver) {
			vm.thread_interrupt(mut ts)
		}
		return void_value()
	})
	vm.reg('java/lang/Thread', 'isInterrupted', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		if mut ts := vm.thread_state_of_mut(ctx.receiver) {
			return bool_value(ts.interrupt_flag)
		}
		return bool_value(false)
	})
	vm.reg('java/lang/Thread', 'getName', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Thread')!
		v := vm.inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;') or { return null_value() }
		if !is_null(v) {
			return v
		}
		return reference_value(vm.alloc_string_uninterned(string_to_units('Thread-${ctx.receiver.id}'))!)
	})
	vm.reg('java/lang/Thread', 'setName', '(Ljava/lang/String;)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Thread')!
		vm.set_inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;', args[0])!
		return void_value()
	})
	vm.reg('java/lang/Thread', 'getId', '()J', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		if mut ts := vm.thread_state_of_mut(ctx.receiver) {
			return long_value(i64(ts.id))
		}
		return long_value(i64(ctx.receiver.id))
	})
	vm.reg('java/lang/Thread', 'setDaemon', '(Z)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		if mut ts := vm.thread_state_of_mut(ctx.receiver) {
			ts.daemon = args[0].i != 0
		}
		return void_value()
	})
	vm.reg('java/lang/Thread', 'isDaemon', '()Z', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		if mut ts := vm.thread_state_of_mut(ctx.receiver) {
			return bool_value(ts.daemon)
		}
		return bool_value(false)
	})
	vm.reg('java/lang/Thread', 'yield', '()V', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return void_value()
	})
	vm.reg('java/lang/Thread', 'setPriority', '(I)V', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return void_value()
	})
	vm.reg('java/lang/Thread', 'setContextClassLoader', '(Ljava/lang/ClassLoader;)V', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return void_value()
	})
	vm.reg('java/lang/Thread', 'getContextClassLoader', '()Ljava/lang/ClassLoader;', fn (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
		return null_value()
	})
}

// --------------------------------------------------------------------------
// Enum
// --------------------------------------------------------------------------

fn (mut vm Vm) register_enum_natives() {
	vm.reg('java/lang/Enum', '<init>', '(Ljava/lang/String;I)V', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Enum')!
		vm.set_inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;', args[0])!
		vm.set_inst_slot(rc, ctx.receiver, 'ordinal:I', args[1])!
		return void_value()
	})
	vm.reg('java/lang/Enum', 'name', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Enum')!
		return vm.inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;') or { return null_value() }
	})
	vm.reg('java/lang/Enum', 'ordinal', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Enum')!
		return vm.inst_slot(rc, ctx.receiver, 'ordinal:I') or { return int_value(0) }
	})
	vm.reg('java/lang/Enum', 'toString', '()Ljava/lang/String;', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Enum')!
		return vm.inst_slot(rc, ctx.receiver, 'name:Ljava/lang/String;') or { return null_value() }
	})
	vm.reg('java/lang/Enum', 'compareTo', '(Ljava/lang/Enum;)I', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		rc := vm.resolve_class('java/lang/Enum')!
		a := vm.inst_slot(rc, ctx.receiver, 'ordinal:I') or { int_value(0) }
		b := vm.inst_slot(rc, args[0].ref, 'ordinal:I') or { int_value(0) }
		return int_value_i64(if a.i < b.i { -1 } else if a.i > b.i { 1 } else { 0 })
	})
	vm.reg('java/lang/Enum', 'equals', '(Ljava/lang/Object;)Z', fn (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
		return bool_value(args[0].ref.id == ctx.receiver.id)
	})
	vm.reg('java/lang/Enum', 'hashCode', '()I', fn (mut vm Vm, mut ctx NativeContext, _args []JavaValue) !JavaValue {
		return int_value_i64(jint(ctx.receiver.id))
	})
}

// --------------------------------------------------------------------------
// init hooks (static prefill for synthesized classes)
// --------------------------------------------------------------------------

fn (mut vm Vm) register_hooks() ! {
	vm.init_hooks['java/lang/Math'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'PI', double_value(math.pi))!
		vm.set_static_slot_rc(mut rc, 'E', double_value(math.e))!
	}
	vm.init_hooks['java/util/Locale'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		root := vm.alloc_instance('java/util/Locale', 0)!
		en := vm.alloc_instance('java/util/Locale', 0)!
		us := vm.alloc_instance('java/util/Locale', 0)!
		vm.set_static_slot_rc(mut rc, 'ROOT', reference_value(root))!
		vm.set_static_slot_rc(mut rc, 'ENGLISH', reference_value(en))!
		vm.set_static_slot_rc(mut rc, 'US', reference_value(us))!
	}
	vm.init_hooks['java/lang/StrictMath'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'PI', double_value(math.pi))!
		vm.set_static_slot_rc(mut rc, 'E', double_value(math.e))!
	}
	vm.init_hooks['java/lang/System'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		out := vm.alloc_instance('java/io/PrintStream', 0)!
		err := vm.alloc_instance('java/io/PrintStream', 0)!
		ins := vm.alloc_instance('java/io/InputStream', 0)!
		vm.set_static_slot_rc(mut rc, 'out', reference_value(out))!
		vm.set_static_slot_rc(mut rc, 'err', reference_value(err))!
		vm.set_static_slot_rc(mut rc, 'in', reference_value(ins))!
	}
	vm.init_hooks['java/lang/Integer'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'MAX_VALUE', int_value(2147483647))!
		vm.set_static_slot_rc(mut rc, 'MIN_VALUE', int_value(-2147483648))!
	}
	vm.init_hooks['java/lang/Long'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'MAX_VALUE', long_value(9223372036854775807))!
		vm.set_static_slot_rc(mut rc, 'MIN_VALUE', long_value(i64(-9223372036854775808)))!
	}
	vm.init_hooks['java/lang/Short'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'MAX_VALUE', short_value(32767))!
		vm.set_static_slot_rc(mut rc, 'MIN_VALUE', short_value(-32768))!
	}
	vm.init_hooks['java/lang/Byte'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'MAX_VALUE', byte_value(127))!
		vm.set_static_slot_rc(mut rc, 'MIN_VALUE', byte_value(-128))!
	}
	vm.init_hooks['java/lang/Character'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'MAX_VALUE', char_value(u16(65535)))!
		vm.set_static_slot_rc(mut rc, 'MIN_VALUE', char_value(u16(0)))!
	}
	vm.init_hooks['java/lang/Double'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'MAX_VALUE', double_value(math.f64_from_bits(0x7FEFFFFFFFFFFFFF)))!
		vm.set_static_slot_rc(mut rc, 'MIN_VALUE', double_value(math.f64_from_bits(1)))!
		vm.set_static_slot_rc(mut rc, 'POSITIVE_INFINITY', double_value(math.inf(1)))!
		vm.set_static_slot_rc(mut rc, 'NEGATIVE_INFINITY', double_value(-math.inf(1)))!
		vm.set_static_slot_rc(mut rc, 'NaN', double_value(math.inf(1) * 0.0))!
	}
	vm.init_hooks['java/lang/Float'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		vm.set_static_slot_rc(mut rc, 'MAX_VALUE', float_value(math.f32_from_bits(0x7F7FFFFF)))!
		vm.set_static_slot_rc(mut rc, 'MIN_VALUE', float_value(math.f32_from_bits(1)))!
		vm.set_static_slot_rc(mut rc, 'POSITIVE_INFINITY', float_value(f32(math.inf(1))))!
		vm.set_static_slot_rc(mut rc, 'NEGATIVE_INFINITY', float_value(-f32(math.inf(1))))!
		vm.set_static_slot_rc(mut rc, 'NaN', float_value(f32(math.inf(1)) * f32(0.0)))!
	}
	vm.init_hooks['java/lang/Boolean'] = fn (mut vm Vm, mut rc &RuntimeClass) ! {
		f := vm.alloc_instance('java/lang/Boolean', 1)!
		vm.heap(f)!.slots[0] = bool_value(false)
		t := vm.alloc_instance('java/lang/Boolean', 1)!
		vm.heap(t)!.slots[0] = bool_value(true)
		vm.set_static_slot_rc(mut rc, 'FALSE', reference_value(f))!
		vm.set_static_slot_rc(mut rc, 'TRUE', reference_value(t))!
	}
}

fn (mut vm Vm) set_static_slot_rc(mut rc &RuntimeClass, name string, v JavaValue) ! {
	for i, e in rc.static_layout {
		if e.name == name {
			rc.statics[i] = v
			return
		}
	}
	return VmError{ kind: .runtime, message: 'static ${name} missing on ${rc.name}', offset: -1 }
}
