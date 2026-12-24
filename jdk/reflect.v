module jdk

import vjvm.core

// java.lang.reflect: Method/Field/Constructor/Modifier over the engine's
// RuntimeClass metadata. Reflection objects are synth instances carrying
// (declaringClass, name, descriptor, modifiers) slots; invoke re-derives the
// MethodTarget through methods_by_key['name:desc'].

const reflect_wrapper_for = {
	'I': 'java/lang/Integer'
	'J': 'java/lang/Long'
	'S': 'java/lang/Short'
	'B': 'java/lang/Byte'
	'F': 'java/lang/Float'
	'D': 'java/lang/Double'
	'Z': 'java/lang/Boolean'
	'C': 'java/lang/Character'
}

const prim_desc_name = {
	'I': 'int'
	'J': 'long'
	'S': 'short'
	'B': 'byte'
	'F': 'float'
	'D': 'double'
	'Z': 'boolean'
	'C': 'char'
	'V': 'void'
}

const prim_mirror_desc = {
	'int':     'I'
	'long':    'J'
	'short':   'S'
	'byte':    'B'
	'float':   'F'
	'double':  'D'
	'boolean': 'Z'
	'char':    'C'
	'void':    'V'
}

// desc_of_class_mirror turns a java/lang/Class mirror into a descriptor:
// object mirrors carry the internal name, primitive mirrors 'int' etc., and
// array mirrors already hold the full descriptor.
fn desc_of_class_mirror(mut vm core.Vm, mirror core.ObjectRef) !string {
	o := vm.heap(mirror)!
	name := o.mirror_of
	if name.starts_with('[') {
		return name
	}
	if d := prim_mirror_desc[name] {
		return d
	}
	return 'L${name};'
}

fn class_mirror_of_desc(mut vm core.Vm, desc string) !core.JavaValue {
	if desc.starts_with('[') {
		return core.reference_value(vm.class_mirror(desc)!)
	}
	if desc.starts_with('L') {
		return core.reference_value(vm.class_mirror(desc[1..desc.len - 1])!)
	}
	name := prim_desc_name[desc] or { return core.reference_value(vm.alloc_class_mirror(desc)!) }
	return core.reference_value(vm.alloc_class_mirror(name)!)
}

fn reflect_box(mut vm core.Vm, v core.JavaValue, desc string) !core.JavaValue {
	if v.kind == .reference || desc.len == 0 {
		return v
	}
	wrapper := reflect_wrapper_for[desc[0..1]] or { return v }
	return alloc_box(mut vm, wrapper, v)
}

// reflect_unbox_arg converts a boxed wrapper (or null) into a raw JavaValue
// for the primitive slot described by desc; null for a primitive is an NPE.
fn reflect_unbox_arg(mut vm core.Vm, mut ts &core.ThreadState, arg core.JavaValue, desc string, idx int) !core.JavaValue {
	if desc.len > 0 && desc[0] == `L` {
		return arg
	}
	if desc.starts_with('[') {
		return arg
	}
	if core.is_null(arg) {
		return vm.throw_java(mut ts, 'java/lang/NullPointerException',
			'IllegalArgumentException: argument ${idx} is null for primitive parameter')
	}
	return vm.unbox(arg.ref)!
}

fn reflect_alloc_member(mut vm core.Vm, cls string, rc &core.RuntimeClass, name string, desc string, modifiers u16) !core.ObjectRef {
	ref := vm.alloc_instance(cls, 4)!
	sname := core.reference_value(vm.alloc_string_uninterned(core.string_to_units(name))!)
	sdesc := core.reference_value(vm.alloc_string_uninterned(core.string_to_units(desc))!)
	mut o := vm.heap(ref)!
	o.slots[0] = core.reference_value(rc.mirror)
	o.slots[1] = sname
	o.slots[2] = sdesc
	o.slots[3] = core.int_value(modifiers)
	return ref
}

fn reflect_member_slots(mut vm core.Vm, r core.ObjectRef) !(core.ObjectRef, string, string, u16) {
	o := vm.heap(r)!
	if o.slots.len < 4 {
		return core.VmError{ kind: .runtime, message: 'bad reflection object', offset: -1 }
	}
	clazz := o.slots[0]
	name := vm.string_of_ref(o.slots[1].ref)!
	desc := vm.string_of_ref(o.slots[2].ref)!
	mods := o.slots[3].i
	return clazz.ref, name, desc, u16(mods)
}

fn reflect_method_obj(mut vm core.Vm, rc &core.RuntimeClass, m &core.MethodInfo) !core.ObjectRef {
	return reflect_alloc_member(mut vm, 'java/lang/reflect/Method', rc, m.name, m.descriptor, m.access)!
}

fn reflect_field_obj(mut vm core.Vm, rc &core.RuntimeClass, f &core.FieldInfo) !core.ObjectRef {
	return reflect_alloc_member(mut vm, 'java/lang/reflect/Field', rc, f.name, f.descriptor, f.access)!
}

fn reflect_ctor_obj(mut vm core.Vm, rc &core.RuntimeClass, m &core.MethodInfo) !core.ObjectRef {
	return reflect_alloc_member(mut vm, 'java/lang/reflect/Constructor', rc, '<init>', m.descriptor, m.access)!
}

fn reflect_resolve_member(mut vm core.Vm, r core.ObjectRef) !core.MethodTarget {
	clazz, name, desc, _ := reflect_member_slots(mut vm, r)!
	cobj := vm.heap(clazz)!
	rc := vm.resolve_class(cobj.mirror_of)!
	mt := vm.resolve_method(rc, name, desc) or {
		return core.VmError{ kind: .runtime, message: 'method vanished: ${cobj.mirror_of}.${name}${desc}', offset: -1 }
	}
	return mt
}

// modifier_str renders Modifier.toString's standard order.
fn modifier_str(mods u16) string {
	mut out := ''
	if mods & core.acc_public != 0 { out += 'public ' }
	if mods & core.acc_private != 0 { out += 'private ' }
	if mods & core.acc_protected != 0 { out += 'protected ' }
	if mods & core.acc_static != 0 { out += 'static ' }
	if mods & core.acc_final != 0 { out += 'final ' }
	if mods & core.acc_synchronized != 0 { out += 'synchronized ' }
	if mods & core.acc_interface != 0 { out += 'interface ' }
	if mods & core.acc_abstract != 0 { out += 'abstract ' }
	if mods & core.acc_native != 0 { out += 'native ' }
	if mods & core.acc_volatile != 0 { out += 'volatile ' }
	if mods & core.acc_strict != 0 { out += 'strictfp ' }
	return out
}

fn reflect_type_name(desc string) string {
	if desc.starts_with('[') {
		return desc.replace('/', '.').replace(';', '').replace('L', '')
	}
	if desc.len > 0 && desc[0] == `L` {
		return desc[1..desc.len - 1].replace('/', '.')
	}
	return match desc {
		'I' { 'int' }
		'J' { 'long' }
		'S' { 'short' }
		'B' { 'byte' }
		'F' { 'float' }
		'D' { 'double' }
		'Z' { 'boolean' }
		'C' { 'char' }
		'V' { 'void' }
		else { desc }
	}
}

// collect_public_methods walks the class chain plus interfaces, dedup by
// name:desc, most-derived wins.
fn reflect_collect_methods(mut vm core.Vm, rc &core.RuntimeClass, mut seen map[string]bool, mut out []core.ObjectRef) ! {
	for _, m in rc.methods_by_key {
		key := '${m.name}:${m.descriptor}'
		if key in seen || m.name.starts_with('<') {
			continue
		}
		if m.access & core.acc_public == 0 || m.access & (core.acc_synthetic | core.acc_bridge) != 0 {
			continue
		}
		seen[key] = true
		out << reflect_method_obj(mut vm, rc, m)!
	}
	for ifc in rc.interfaces {
		reflect_collect_methods(mut vm, ifc, mut seen, mut out)!
	}
	if sup := rc.superc {
		reflect_collect_methods(mut vm, sup, mut seen, mut out)!
	}
}

// --------------------------------------------------------------------------
// Registration
// --------------------------------------------------------------------------

pub fn register_reflect(mut vm core.Vm) {
	vm.register_jdk_class(
		name:    'java/lang/reflect/Method'
		super_c: 'java/lang/Object'
		fields:  [
			core.jdk_field('clazz', 'Ljava/lang/Class;'),
			core.jdk_field('name', 'Ljava/lang/String;'),
			core.jdk_field('desc', 'Ljava/lang/String;'),
			core.jdk_field('modifiers', 'I'),
		]
	)
	vm.register_jdk_class(
		name:    'java/lang/reflect/Field'
		super_c: 'java/lang/Object'
		fields:  [
			core.jdk_field('clazz', 'Ljava/lang/Class;'),
			core.jdk_field('name', 'Ljava/lang/String;'),
			core.jdk_field('type', 'Ljava/lang/String;'),
			core.jdk_field('modifiers', 'I'),
		]
	)
	vm.register_jdk_class(
		name:    'java/lang/reflect/Constructor'
		super_c: 'java/lang/Object'
		fields:  [
			core.jdk_field('clazz', 'Ljava/lang/Class;'),
			core.jdk_field('name', 'Ljava/lang/String;'),
			core.jdk_field('desc', 'Ljava/lang/String;'),
			core.jdk_field('modifiers', 'I'),
		]
	)
	vm.register_jdk_class(core.jdk_class('java/lang/reflect/Modifier', 'java/lang/Object'))
	register_class_reflection(mut vm)
	register_method_reflection(mut vm)
	register_field_reflection(mut vm)
	register_ctor_reflection(mut vm)
	register_modifier_natives(mut vm)
}

const acc_enum_flag = 0x4000

const prim_mirror_desc_map = {
	'int':     'I'
	'long':    'J'
	'short':   'S'
	'byte':    'B'
	'float':   'F'
	'double':  'D'
	'boolean': 'Z'
	'char':    'C'
}

fn prim_mirror_to_desc(name string) string {
	return prim_mirror_desc_map[name] or { 'Ljava/lang/Object;' }
}

fn register_class_reflection(mut vm core.Vm) {
	vm.register_native('java/lang/Class', 'forName', '(Ljava/lang/String;)Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			name := vm.string_of(args[0])!
			rc := vm.resolve_class(name.replace('.', '/')) or {
				return vm.throw_java(mut ctx.thread, 'java/lang/ClassNotFoundException', name)
			}
			return core.reference_value(rc.mirror)
		})
	vm.register_native('java/lang/Class', 'isPrimitive', '()Z',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			mn := o.mirror_of
			// primitive mirrors carry either the descriptor ('I') or the prim
			// name ('int') depending on how the Class object was obtained
			return core.bool_value(mn in ['I', 'J', 'D', 'F', 'S', 'B', 'C', 'Z', 'V']
				|| mn in ['int', 'long', 'double', 'float', 'short', 'byte', 'char', 'boolean', 'void'])
		})
	vm.register_native('java/lang/Class', 'isEnum', '()Z',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(ctx.receiver)!
			if o.mirror_of.starts_with('[') {
				return core.bool_value(false)
			}
			rc := vm.resolve_class(o.mirror_of)!
			return core.bool_value(rc.class.access & acc_enum_flag != 0)
		})
	vm.register_native('java/lang/Class', 'getInterfaces', '()[Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			rc := vm.resolve_class(o.mirror_of)!
			mut refs := []core.ObjectRef{}
			for ifc in rc.interfaces {
				refs << ifc.mirror
			}
			arr := vm.alloc_array(.reference, 'Ljava/lang/Class;', refs.len)!
			mut ao := vm.heap(arr)!
			for i, r in refs {
				ao.arr[i] = core.reference_value(r)
			}
			return core.reference_value(arr)
		})
	vm.register_native('java/lang/Class', 'getResource', '(Ljava/lang/String;)Ljava/net/URL;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			name := vm.string_of(args[0]) or { return core.null_value() }
			o := vm.heap(ctx.receiver) or { return err }
			lookup := class_resource_name(o.mirror_of, name)
			data := vm.resource_on_loader(core.null_ref, lookup) or { return core.null_value() }
			ref := vm.alloc_instance('java/net/URL', 5) or { return err }
			rc := vm.resolve_class('java/net/URL') or { return err }
			proto := vm.new_java_string(core.string_to_units('file')) or { return err }
			fname := vm.new_java_string(core.string_to_units(lookup)) or { return err }
			vm.set_inst_slot(rc, ref, 'protocol:Ljava/lang/String;', proto) or { return err }
			vm.set_inst_slot(rc, ref, 'file:Ljava/lang/String;', fname) or { return err }
			_ = data
			return core.reference_value(ref)
		})
	vm.register_native('java/lang/Class', 'getResourceAsStream', '(Ljava/lang/String;)Ljava/io/InputStream;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			name := vm.string_of(args[0]) or { return core.null_value() }
			o := vm.heap(ctx.receiver) or { return err }
			lookup := class_resource_name(o.mirror_of, name)
			data := vm.resource_on_loader(core.null_ref, lookup) or { return core.null_value() }
			return vm.make_byte_array_stream(data, mut ctx.thread) or { return err }
		})
	vm.register_native('java/lang/Class', 'cast', '(Ljava/lang/Object;)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			if core.is_null(args[0]) {
				return args[0]
			}
			arg_obj := vm.heap(args[0].ref)!
			arg_rc := vm.resolve_class(arg_obj.class_name)!
			target := vm.resolve_class(o.mirror_of)!
			mut c2 := arg_rc
			for {
				if c2.name == target.name {
					return args[0]
				}
				c2 = c2.superc or {
					return vm.throw_java(mut ctx.thread, 'java/lang/ClassCastException', arg_obj.class_name + ' cannot be cast to ' + o.mirror_of)
				}
			}
		})
	vm.register_native('java/lang/Class', 'getClassLoader', '()Ljava/lang/ClassLoader;',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return core.reference_value(vm.platform_cl_ref() or { return err })
		})
	vm.register_jdk_class(core.jdk_class('java/lang/reflect/Array', 'java/lang/Object'))
	vm.register_native('java/lang/reflect/Array', 'getLength', '(Ljava/lang/Object;)I',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			if core.is_null(args[0]) {
				return core.int_value(0)
			}
			o := vm.heap(args[0].ref)!
			return core.int_value(o.arr.len)
		})
	vm.register_native('java/lang/reflect/Array', 'get', '(Ljava/lang/Object;I)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			o := vm.heap(args[0].ref)!
			i := int(args[1].i)
			if i < 0 || i >= o.arr.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/ArrayIndexOutOfBoundsException', 'index ${i}, length ${o.arr.len}')
			}
			e := o.arr[i]
			if o.elem_kind != .reference {
				return reflect_box(mut vm, e, o.elem_desc)!
			}
			return e
		})
	vm.register_native('java/lang/reflect/Array', 'set', '(Ljava/lang/Object;ILjava/lang/Object;)V',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut o := vm.heap(args[0].ref)!
			i := int(args[1].i)
			if i < 0 || i >= o.arr.len {
				return vm.throw_java(mut ctx.thread, 'java/lang/ArrayIndexOutOfBoundsException', 'index ${i}, length ${o.arr.len}')
			}
			mut val := args[2]
			if o.elem_kind != .reference && !core.is_null(val) {
				vo := vm.heap(val.ref)!
				if vo.kind == .instance && vo.slots.len == 1 {
					val = vo.slots[0]
				}
			}
			o.arr[i] = val
			return core.void_value()
		})
	vm.register_native('java/lang/reflect/Array', 'newInstance', '(Ljava/lang/Class;I)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			o := vm.heap(args[0].ref)!
			edesc := if o.mirror_of.starts_with('[') {
				o.mirror_of
			} else if o.mirror_of.starts_with('L') {
				o.mirror_of
			} else {
				prim_mirror_to_desc(o.mirror_of)
			}
			ek := core.field_descriptor_kind(edesc) or { core.ValueKind.reference }
			n := int(args[1].i)
			if n < 0 {
				return vm.throw_java(mut ctx.thread, 'java/lang/NegativeArraySizeException', '${n}')
			}
			arr := vm.alloc_array(ek, edesc, n)!
			return core.reference_value(arr)
		})
	c := 'java/lang/Class'
	vm.register_native(c, 'getDeclaredMethods', '()[Ljava/lang/reflect/Method;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			rc := vm.resolve_class(o.mirror_of)!
			mut refs := []core.ObjectRef{}
			for m in rc.class.methods {
				if m.name.starts_with('<') {
					continue
				}
				refs << reflect_method_obj(mut vm, rc, m)!
			}
			return reflect_ref_array(mut vm, refs)!
		})
	vm.register_native(c, 'getMethods', '()[Ljava/lang/reflect/Method;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			rc := vm.resolve_class(o.mirror_of)!
			mut refs := []core.ObjectRef{}
			mut seen := map[string]bool{}
			reflect_collect_methods(mut vm, rc, mut seen, mut refs)!
			return reflect_ref_array(mut vm, refs)!
		})
	vm.register_native(c, 'getDeclaredConstructors', '()[Ljava/lang/reflect/Constructor;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			rc := vm.resolve_class(o.mirror_of)!
			mut refs := []core.ObjectRef{}
			for m in rc.class.methods {
				if m.name != '<init>' || m.access & (core.acc_synthetic | core.acc_bridge) != 0 {
					continue
				}
				refs << reflect_ctor_obj(mut vm, rc, m)!
			}
			return reflect_ref_array(mut vm, refs)!
		})
	vm.register_native(c, 'getConstructors', '()[Ljava/lang/reflect/Constructor;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			rc := vm.resolve_class(o.mirror_of)!
			mut refs := []core.ObjectRef{}
			for m in rc.class.methods {
				if m.name != '<init>' || m.access & core.acc_public == 0
					|| m.access & (core.acc_synthetic | core.acc_bridge) != 0 {
					continue
				}
				refs << reflect_ctor_obj(mut vm, rc, m)!
			}
			return reflect_ref_array(mut vm, refs)!
		})
	vm.register_native(c, 'getDeclaredFields', '()[Ljava/lang/reflect/Field;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			rc := vm.resolve_class(o.mirror_of)!
			mut refs := []core.ObjectRef{}
			for f in rc.class.fields {
				refs << reflect_field_obj(mut vm, rc, f)!
			}
			return reflect_ref_array(mut vm, refs)!
		})
	vm.register_native(c, 'getFields', '()[Ljava/lang/reflect/Field;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			mut rc := vm.resolve_class(o.mirror_of)!
			mut refs := []core.ObjectRef{}
			for {
				for f in rc.class.fields {
					if f.access & core.acc_public != 0 {
						refs << reflect_field_obj(mut vm, rc, f)!
					}
				}
				rc = rc.superc or { break }
			}
			return reflect_ref_array(mut vm, refs)!
		})
	// single-field lookups: getField walks the chain (public only)
	for spec in [
		NativeSpec{ name: 'getField', declared: false, public_only: true },
		NativeSpec{ name: 'getDeclaredField', declared: true, public_only: false },
	] {
		s := spec
		vm.register_native(c, s.name, '(Ljava/lang/String;)Ljava/lang/reflect/Field;',
			fn [s] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				mut rc := vm.resolve_class(o.mirror_of)!
				name := vm.string_of_ref(args[0].ref)!
				mut found := ?&core.FieldInfo(none)
				for {
					for i in 0 .. rc.class.fields.len {
						f := &rc.class.fields[i]
						if f.name != name {
							continue
						}
						if s.public_only && f.access & core.acc_public == 0 {
							continue
						}
						found = f
						break
					}
					if found != none || s.declared {
						break
					}
					rc = rc.superc or { break }
				}
				f := found or {
					return vm.throw_java(mut ctx.thread, 'java/lang/NoSuchFieldException',
						'${o.mirror_of}.${name}')
				}
				return core.reference_value(reflect_field_obj(mut vm, rc, f)!)
			})
	}
	vm.register_native(c, 'getModifiers', '()I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			rc := vm.resolve_class(o.mirror_of)!
			return core.int_value(rc.class.access)
		})
	// lookup by name + parameter-type mirrors
	for spec in [
		NativeSpec{ name: 'getMethod', declared: false, public_only: true },
		NativeSpec{ name: 'getDeclaredMethod', declared: true, public_only: false },
	] {
		s := spec
		vm.register_native(c, s.name, '(Ljava/lang/String;[Ljava/lang/Class;)Ljava/lang/reflect/Method;',
			fn [s] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				mut rc := vm.resolve_class(o.mirror_of)!
				name := vm.string_of_ref(args[0].ref)!
				desc := reflect_params_desc(mut vm, args[1])! // '(params)' — return type not matched
				mut found := ?&core.MethodInfo(none)
				for {
					for _, m in rc.methods_by_key {
						if m.name != name || m.name.starts_with('<') {
							continue
						}
						if !m.descriptor.starts_with(desc) {
							continue
						}
						if s.public_only && m.access & core.acc_public == 0 {
							continue
						}
						if m.access & (core.acc_synthetic | core.acc_bridge) != 0 {
							continue
						}
						found = m
						break
					}
					if found != none || s.declared {
						break
					}
					rc = rc.superc or { break }
				}
				m := found or {
					return vm.throw_java(mut ctx.thread, 'java/lang/NoSuchMethodException',
						'${o.mirror_of}.${name}${desc}...')
				}
				return core.reference_value(reflect_method_obj(mut vm, rc, m)!)
			})
	}
	for spec in [
		NativeSpec{ name: 'getConstructor', declared: false, public_only: true },
		NativeSpec{ name: 'getDeclaredConstructor', declared: true, public_only: false },
	] {
		s := spec
		vm.register_native(c, s.name, '([Ljava/lang/Class;)Ljava/lang/reflect/Constructor;',
			fn [s] (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				o := vm.heap(ctx.receiver)!
				rc := vm.resolve_class(o.mirror_of)!
				desc := (reflect_params_desc(mut vm, args[0]) or { return err }) + ')V'
				key := '<init>:${desc}'
				m := rc.methods_by_key[key] or {
					return vm.throw_java(mut ctx.thread, 'java/lang/NoSuchMethodException',
						'${o.mirror_of}<init>${desc}')
				}
				if s.public_only && m.access & core.acc_public == 0 {
					return vm.throw_java(mut ctx.thread, 'java/lang/NoSuchMethodException', 'not public')
				}
				return core.reference_value(reflect_ctor_obj(mut vm, rc, m)!)
			})
	}
}

struct ModSpec {
	name string
	bit  u16
}

struct NativeSpec {
	name        string
	declared    bool
	public_only bool
}

// reflect_params_desc builds '(params' from a Class[] of parameter mirrors
// (the ')' and return type are not part of method lookup).
fn reflect_params_desc(mut vm core.Vm, arr core.JavaValue) !string {
	mut sb := '('
	if !core.is_null(arr) {
		ao := vm.heap(arr.ref)!
		for v in ao.arr {
			if core.is_null(v) {
				return core.VmError{ kind: .runtime, message: 'null parameter class', offset: -1 }
			}
			d := desc_of_class_mirror(mut vm, v.ref)!
			sb += d
		}
	}
	return sb
}

fn reflect_ref_array(mut vm core.Vm, refs []core.ObjectRef) !core.JavaValue {
	arr := vm.alloc_array(.reference, 'Ljava/lang/Object;', refs.len)!
	mut ao := vm.heap(arr)!
	for i, r in refs {
		ao.arr[i] = core.reference_value(r)
	}
	return core.reference_value(arr)
}

fn register_method_reflection(mut vm core.Vm) {
	m := 'java/lang/reflect/Method'
	vm.register_native(m, 'getName', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_, name, _, _ := reflect_member_slots(mut vm, ctx.receiver)!
			return vm.new_java_string(core.string_to_units(name))!
		})
	vm.register_native(m, 'getModifiers', '()I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_, _, _, mods := reflect_member_slots(mut vm, ctx.receiver)!
			return core.int_value(mods)
		})
	vm.register_native(m, 'getDeclaringClass', '()Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			clazz, _, _, _ := reflect_member_slots(mut vm, ctx.receiver)!
			return core.reference_value(clazz)
		})
	vm.register_native(m, 'getReturnType', '()Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_, _, desc, _ := reflect_member_slots(mut vm, ctx.receiver)!
			mt := core.parse_method_descriptor(desc) or {
				return core.VmError{ kind: .runtime, message: 'bad method descriptor', offset: -1 }
			}
			return class_mirror_of_desc(mut vm, mt.ret)!
		})
	vm.register_native(m, 'getParameterTypes', '()[Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_, _, desc, _ := reflect_member_slots(mut vm, ctx.receiver)!
			mt := core.parse_method_descriptor(desc) or {
				return core.VmError{ kind: .runtime, message: 'bad method descriptor', offset: -1 }
			}
			mut mirrors := []core.JavaValue{}
			for a in mt.args {
				mirrors << class_mirror_of_desc(mut vm, a)!
			}
			arr := vm.alloc_array(.reference, 'Ljava/lang/Class;', mirrors.len)!
			mut ao := vm.heap(arr)!
			for i, mv in mirrors {
				ao.arr[i] = mv
			}
			return core.reference_value(arr)
		})
	vm.register_native(m, 'toString', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			clazz, name, desc, mods := reflect_member_slots(mut vm, ctx.receiver)!
			mt := core.parse_method_descriptor(desc) or {
				return core.VmError{ kind: .runtime, message: 'bad method descriptor', offset: -1 }
			}
			co := vm.heap(clazz)!
			mut s := modifier_str(mods) + reflect_type_name(mt.ret) + ' '
			s += co.mirror_of.replace('/', '.') + '.' + name + '('
			for i, a in mt.args {
				if i > 0 {
					s += ','
				}
				s += reflect_type_name(a)
			}
			s += ')'
			return vm.new_java_string(core.string_to_units(s))!
		})
	vm.register_native(m, 'setAccessible', '(Z)V',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return core.void_value() // access checks are always permitted
		})
	vm.register_native(m, 'invoke', '(Ljava/lang/Object;[Ljava/lang/Object;)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mt := reflect_resolve_member(mut vm, ctx.receiver)!
			mut jargs := []core.JavaValue{}
			if !core.is_null(args[1]) {
				ao := vm.heap(args[1].ref)!
				for i, av in ao.arr {
					argdesc := if i < mt.m.desc.args.len {
						mt.m.desc.args[i]
					} else {
						'Ljava/lang/Object;'
					}
					jargs << reflect_unbox_arg(mut vm, mut ctx.thread, av, argdesc, i)!
				}
			}
			recv := if mt.m.access & core.acc_static != 0 { core.null_ref } else { args[0].ref }
			mut ts := ctx.thread
			r := vm.call_target(mt, recv, jargs, mut ts) or { return core.normalize_uncaught(err) }
			if mt.m.desc.ret == 'V' {
				return core.null_value()
			}
			return reflect_box(mut vm, r, mt.m.desc.ret)!
		})
}

fn register_field_reflection(mut vm core.Vm) {
	m := 'java/lang/reflect/Field'
	vm.register_native(m, 'getName', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_, name, _, _ := reflect_member_slots(mut vm, ctx.receiver)!
			return vm.new_java_string(core.string_to_units(name))!
		})
	vm.register_native(m, 'getModifiers', '()I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_, _, _, mods := reflect_member_slots(mut vm, ctx.receiver)!
			return core.int_value(mods)
		})
	vm.register_native(m, 'getType', '()Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			o := vm.heap(ctx.receiver)!
			tdesc := vm.string_of_ref(o.slots[2].ref)!
			return class_mirror_of_desc(mut vm, tdesc)!
		})
	vm.register_native(m, 'getDeclaringClass', '()Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			clazz, _, _, _ := reflect_member_slots(mut vm, ctx.receiver)!
			return core.reference_value(clazz)
		})
	vm.register_native(m, 'toString', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			clazz, name, tdesc, mods := reflect_member_slots(mut vm, ctx.receiver)!
			co := vm.heap(clazz)!
			mut s := modifier_str(mods) + reflect_type_name(tdesc) + ' '
			s += co.mirror_of.replace('/', '.') + '.' + name
			return vm.new_java_string(core.string_to_units(s))!
		})
	vm.register_native(m, 'setAccessible', '(Z)V',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return core.void_value()
		})
	vm.register_native(m, 'get', '(Ljava/lang/Object;)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut ft := reflect_field_target(mut vm, ctx.receiver)!
			mut v := core.null_value()
			if ft.is_static {
				v = ft.rc.statics[ft.slot]
			} else {
				if core.is_null(args[0]) {
					return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'field get on null')
				}
				o := vm.heap(args[0].ref)!
				if int(o.slots.len) > ft.slot {
					v = o.slots[ft.slot]
				}
			}
			return reflect_box(mut vm, v, ft.desc)!
		})
	vm.register_native(m, 'set', '(Ljava/lang/Object;Ljava/lang/Object;)V',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			mut ft := reflect_field_target(mut vm, ctx.receiver)!
			mut val := args[1]
			if ft.desc.len > 0 && ft.desc[0] != `L` && !ft.desc.starts_with('[') {
				val = reflect_unbox_arg(mut vm, mut ctx.thread, args[1], ft.desc, 0)!
			}
			if ft.is_static {
				ft.rc.statics[ft.slot] = val
			} else {
				if core.is_null(args[0]) {
					return vm.throw_java(mut ctx.thread, 'java/lang/NullPointerException', 'field set on null')
				}
				mut o := vm.heap(args[0].ref)!
				if int(o.slots.len) > ft.slot {
					o.slots[ft.slot] = val
				}
			}
			return core.void_value()
		})
}

// reflect_field_target resolves a Field member object to a FieldTarget.
fn reflect_field_target(mut vm core.Vm, member core.ObjectRef) !core.FieldTarget {
	clazz, name, tdesc, _ := reflect_member_slots(mut vm, member)!
	co := vm.heap(clazz)!
	rc := vm.resolve_class(co.mirror_of)!
	ft := vm.resolve_field(rc, name, tdesc) or {
		return core.VmError{ kind: .runtime, message: 'field vanished: ${co.mirror_of}.${name}', offset: -1 }
	}
	return ft
}

fn register_ctor_reflection(mut vm core.Vm) {
	m := 'java/lang/reflect/Constructor'
	vm.register_native(m, 'getName', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			clazz, _, _, _ := reflect_member_slots(mut vm, ctx.receiver)!
			co := vm.heap(clazz)!
			return vm.new_java_string(core.string_to_units(co.mirror_of))!
		})
	vm.register_native(m, 'getModifiers', '()I',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_, _, _, mods := reflect_member_slots(mut vm, ctx.receiver)!
			return core.int_value(mods)
		})
	vm.register_native(m, 'getDeclaringClass', '()Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			clazz, _, _, _ := reflect_member_slots(mut vm, ctx.receiver)!
			return core.reference_value(clazz)
		})
	vm.register_native(m, 'getParameterTypes', '()[Ljava/lang/Class;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			_, _, desc, _ := reflect_member_slots(mut vm, ctx.receiver)!
			mt := core.parse_method_descriptor(desc) or {
				return core.VmError{ kind: .runtime, message: 'bad descriptor', offset: -1 }
			}
			mut mirrors := []core.JavaValue{}
			for a in mt.args {
				mirrors << class_mirror_of_desc(mut vm, a)!
			}
			arr := vm.alloc_array(.reference, 'Ljava/lang/Class;', mirrors.len)!
			mut ao := vm.heap(arr)!
			for i, mv in mirrors {
				ao.arr[i] = mv
			}
			return core.reference_value(arr)
		})
	vm.register_native(m, 'toString', '()Ljava/lang/String;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			clazz, _, desc, mods := reflect_member_slots(mut vm, ctx.receiver)!
			co := vm.heap(clazz)!
			mt := core.parse_method_descriptor(desc) or {
				return core.VmError{ kind: .runtime, message: 'bad descriptor', offset: -1 }
			}
			mut s := modifier_str(mods) + ' ' + co.mirror_of.replace('/', '.') + '('
			for i, a in mt.args {
				if i > 0 {
					s += ','
				}
				s += reflect_type_name(a)
			}
			s += ')'
			return vm.new_java_string(core.string_to_units(s))!
		})
	vm.register_native(m, 'setAccessible', '(Z)V',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, _args []core.JavaValue) !core.JavaValue {
			return core.void_value()
		})
	vm.register_native(m, 'newInstance', '([Ljava/lang/Object;)Ljava/lang/Object;',
		fn (mut vm core.Vm, mut ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			clazz, _, desc, _ := reflect_member_slots(mut vm, ctx.receiver)!
			co := vm.heap(clazz)!
			rc := vm.resolve_class(co.mirror_of)!
			nargs := int(rc.layout.len)
			ref := vm.alloc_instance(co.mirror_of, nargs)!
			mut jargs := []core.JavaValue{}
			if !core.is_null(args[0]) {
				ao := vm.heap(args[0].ref)!
				mt := core.parse_method_descriptor(desc) or {
					return core.VmError{ kind: .runtime, message: 'bad descriptor', offset: -1 }
				}
				for i, av in ao.arr {
					argdesc := if i < mt.args.len { mt.args[i] } else { 'Ljava/lang/Object;' }
					jargs << reflect_unbox_arg(mut vm, mut ctx.thread, av, argdesc, i)!
				}
			}
			mut ts := ctx.thread
			vm.invoke_special_by_name(rc, rc, '<init>', desc, ref, jargs, mut ts) or {
				return core.normalize_uncaught(err)
			}
			return core.reference_value(ref)
		})
}

fn register_modifier_natives(mut vm core.Vm) {
	m := 'java/lang/reflect/Modifier'
	specs := [
		ModSpec{ name: 'isPublic', bit: core.acc_public },
		ModSpec{ name: 'isPrivate', bit: core.acc_private },
		ModSpec{ name: 'isProtected', bit: core.acc_protected },
		ModSpec{ name: 'isStatic', bit: core.acc_static },
		ModSpec{ name: 'isFinal', bit: core.acc_final },
		ModSpec{ name: 'isSynchronized', bit: core.acc_synchronized },
		ModSpec{ name: 'isAbstract', bit: core.acc_abstract },
		ModSpec{ name: 'isInterface', bit: core.acc_interface },
		ModSpec{ name: 'isNative', bit: core.acc_native },
		ModSpec{ name: 'isVolatile', bit: core.acc_volatile },
		ModSpec{ name: 'isTransient', bit: 0x0080 },
	]
	for sp in specs {
		vm.register_native(m, sp.name, '(I)Z',
			fn [sp] (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
				return core.bool_value(int(args[0].i) & int(sp.bit) != 0)
			})
	}
	vm.register_native(m, 'toString', '(I)Ljava/lang/String;',
		fn (mut vm core.Vm, mut _ctx core.NativeContext, args []core.JavaValue) !core.JavaValue {
			return vm.new_java_string(core.string_to_units(modifier_str(u16(args[0].i))))!
		})
}
