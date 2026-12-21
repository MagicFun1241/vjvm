module jdk

import vjvm.core

// Runtime annotation read-back: getAnnotation/isAnnotationPresent/getAnnotations
// on Class, Method, Field and Constructor. Values are delivered through
// lazily-registered proxy classes ('<type>$vjvmImpl') whose slots mirror the
// annotation elements; accessors read those slots.

pub fn register_anno(mut vm core.Vm) {
	vm.register_jdk_class(core.jdk_iface('java/lang/annotation/Annotation', []string{}))
	vm.register_jdk_class(core.jdk_class('java/lang/annotation/RetentionPolicy', 'java/lang/Enum'))
	vm.register_jdk_class(core.jdk_class('java/lang/annotation/ElementType', 'java/lang/Enum'))
	// JDK annotation shapes so `Deprecated.class`-style mirrors resolve
	for meta in ['java/lang/annotation/Retention', 'java/lang/annotation/Target',
		'java/lang/annotation/Documented', 'java/lang/annotation/Inherited',
		'java/lang/annotation/Deprecated', 'java/lang/annotation/Repeatable',
		'java/lang/annotation/SafeVarargs', 'java/lang/annotation/FunctionalInterface',
		'java/lang/Override', 'java/lang/Deprecated'] {
		vm.register_jdk_class(core.jdk_iface(meta, ['java/lang/annotation/Annotation']))
	}
	register_anno_natives(mut vm)
}

// anno_target_annotations collects the RuntimeVisibleAnnotations for a
// reflective member (Method/Field/Constructor slots) or a Class mirror.
fn anno_member_annotations(mut vm core.Vm, receiver core.ObjectRef) ![]&core.AnnotationData {
	o := vm.heap(receiver)!
	match o.class_name {
		'java/lang/Class' {
			rc := vm.resolve_class(o.mirror_of)!
			mut out := []&core.AnnotationData{}
			for i in 0 .. rc.class.annotations.len {
				out << &rc.class.annotations[i]
			}
			return out
		}
		else {
			clazz, name, desc, _ := reflect_member_slots(mut vm, receiver)!
			co := vm.heap(clazz)!
			rc := vm.resolve_class(co.mirror_of)!
			mut out := []&core.AnnotationData{}
			for _, m in rc.methods_by_key {
				if m.name != name || m.descriptor != desc {
					continue
				}
				for i in 0 .. m.annotations.len {
					out << &m.annotations[i]
				}
			}
			for f in rc.class.fields {
				if f.name == name && f.descriptor == desc {
					for i in 0 .. f.annotations.len {
						out << &f.annotations[i]
					}
				}
			}
			return out
		}
	}
}

// anno_find returns the annotation entry matching a requested class name.
fn anno_find(anns []&core.AnnotationData, name string) ?&core.AnnotationData {
	for a in anns {
		if a.type_name == name || a.type_name == 'L${name};' {
			return a
		}
	}
	return none
}

// anno_build materializes the proxy instance carrying parsed element values.
fn anno_build(mut vm core.Vm, mut ts &core.ThreadState, data &core.AnnotationData) !core.JavaValue {
	// ensure the @interface itself is resolvable (its elements define slots)
	irc := vm.resolve_class(data.type_name)!
	proxy := data.type_name + '$vjvmImpl'
	mut exists := false
	if _ := vm.inner.synth_by_name[proxy] {
		exists = true
	}
	if !exists {
		mut fields := [core.jdk_field('annoType', 'Ljava/lang/Class;')]
		mut methods := []core.JdkMethod{}
		methods << core.jdk_method('annotationType', '()Ljava/lang/Class;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				pc := vm.resolve_class(o.class_name)!
				slot := pc.field_slot['annoType:Ljava/lang/Class;'] or { return core.null_value() }
				return o.slots[slot]
			})
		for _, em in irc.methods_by_key {
			if em.name.starts_with('<') {
				continue
			}
			fields << core.jdk_field(em.name, em.desc.ret)
			pname := em.name
			pdesc := em.desc.ret
			methods << core.jdk_method(pname, em.descriptor,
				fn [pname, pdesc] (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
					o := vm.heap(ctx.receiver)!
					pc := vm.resolve_class(o.class_name)!
					slot := pc.field_slot['${pname}:${pdesc}'] or { return core.null_value() }
					return o.slots[slot]
				})
		}
		vm.register_jdk_class(
			name:    proxy
			super_c: 'java/lang/Object'
			ifaces:  [data.type_name, 'java/lang/annotation/Annotation']
			fields:  fields
			methods: methods
		)
	}
	// allocate the proxy and fill element slots from parsed pairs + defaults
	rc := vm.resolve_class(proxy)!
	ref := vm.alloc_instance(proxy, int(rc.layout.len))!
	vm.set_inst_slot(rc, ref, 'annoType:Ljava/lang/Class;', core.reference_value(irc.mirror))!
	for fname, fv in data.pairs {
		fd := anno_element_desc(rc, fname) or { continue }
		set_anno_slot(mut vm, mut ts, rc, ref, fname, fd, fv)!
	}
	// fill defaults for elements not present in the pairs
	for _, em in irc.methods_by_key {
		if em.name.starts_with('<') || em.anno_default == none {
			continue
		}
		mut have := false
		for pname, _ in data.pairs {
			if pname == em.name {
				have = true
			}
		}
		if have {
			continue
		}
		fd := anno_element_desc(rc, em.name) or { continue }
		if dv := em.anno_default {
			set_anno_slot(mut vm, mut ts, rc, ref, em.name, fd, dv)!
		}
	}
	return core.reference_value(ref)
}

// anno_element_desc finds the field descriptor of an element slot.
fn anno_element_desc(rc &core.RuntimeClass, name string) !string {
	for f in rc.class.fields {
		if f.name == name {
			return f.descriptor
		}
	}
	return core.VmError{ kind: .runtime, message: 'annotation element missing: ${name}', offset: -1 }
}

// set_anno_slot converts a parsed AnnValue to the element's declared type and
// stores it in the proxy instance slot.
fn set_anno_slot(mut vm core.Vm, mut ts &core.ThreadState, rc &core.RuntimeClass, ref core.ObjectRef, name string, desc string, v &core.AnnValue) ! {
	val := anno_val_to_java(mut vm, mut ts, v, desc) or { return err }
	vm.set_inst_slot(rc, ref, '${name}:${desc}', val)!
}

// anno_val_to_java converts a parsed element value to a JavaValue of the
// declared descriptor (primitives stay raw; they are boxed on read).
fn anno_val_to_java(mut vm core.Vm, mut ts &core.ThreadState, v &core.AnnValue, desc string) !core.JavaValue {
	if desc.starts_with('[') {
		elem := desc[1..]
		n := if v.kind == .arr { v.arr.len } else { 1 }
		arr := vm.alloc_array(core.field_descriptor_kind(desc) or { core.ValueKind.reference }, desc, n)!
		mut ao := vm.heap(arr)!
		for i in 0 .. n {
			ev := if v.kind == .arr { v.arr[i] } else { v }
			ao.arr[i] = anno_val_to_java(mut vm, mut ts, ev, elem) or { return err }
		}
		return core.reference_value(arr)
	}
	if desc.len > 0 && desc[0] == `L` {
		cls := desc[1..desc.len - 1]
		if cls == 'java/lang/String' {
			return core.reference_value(vm.alloc_string_uninterned(core.string_to_units(v.s))!)
		}
		if cls == 'java/lang/Class' {
			return class_mirror_of_desc(mut vm, v.s)!
		}
		if cls == 'java/lang/annotation/Annotation' {
			if a := v.anno {
				return anno_build(mut vm, mut ts, a)!
			}
			return core.null_value()
		}
		// enum constant: allocate the enum instance and set its name slot
		erc := vm.resolve_class(cls)!
		eref := vm.alloc_instance(cls, int(erc.layout.len))!
		name_ref := core.reference_value(vm.alloc_string_uninterned(core.string_to_units(v.s))!)
		vm.set_inst_slot(erc, eref, 'name:Ljava/lang/String;', name_ref)!
		return core.reference_value(eref)
	}
	// primitive element
	match desc {
		'J' { return core.long_value(v.i) }
		'F' { return core.float_value(f32(v.f)) }
		'D' { return core.double_value(v.f) }
		'C' { return core.char_value(u16(v.i)) }
		'Z' { return core.bool_value(v.i != 0) }
		else { return core.int_value_i64(v.i) }
	}
}

fn register_anno_natives(mut vm core.Vm) {
	for cls in ['java/lang/Class', 'java/lang/reflect/Method', 'java/lang/reflect/Field',
		'java/lang/reflect/Constructor'] {
		vm.register_native(cls, 'getAnnotation', '(Ljava/lang/Class;)Ljava/lang/annotation/Annotation;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.null_value()
				}
				mo := vm.heap(args[0].ref)!
				anns := anno_member_annotations(mut vm, ctx.receiver)!
				data := anno_find(anns, mo.mirror_of) or { return core.null_value() }
				return anno_build(mut vm, mut ctx.thread, data) or { return err }
			})
		vm.register_native(cls, 'isAnnotationPresent', '(Ljava/lang/Class;)Z',
			fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				if core.is_null(args[0]) {
					return core.bool_value(false)
				}
				mo := vm.heap(args[0].ref)!
				anns := anno_member_annotations(mut vm, ctx.receiver)!
				return core.bool_value(anno_find(anns, mo.mirror_of) != none)
			})
		vm.register_native(cls, 'getAnnotations', '()[Ljava/lang/annotation/Annotation;',
			fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
				anns := anno_member_annotations(mut vm, ctx.receiver)!
				mut refs := []core.ObjectRef{}
				for a in anns {
					v := anno_build(mut vm, mut ctx.thread, a) or { continue }
					refs << v.ref
				}
				arr := vm.alloc_array(.reference, 'Ljava/lang/annotation/Annotation;', refs.len)!
				mut ao := vm.heap(arr)!
				for i, r in refs {
					ao.arr[i] = core.reference_value(r)
				}
				return core.reference_value(arr)
			})
	}
}
