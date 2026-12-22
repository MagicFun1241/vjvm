module core

// invokedynamic support: bootstrap-method resolution and call-site caching
// (JVMS 5.4.3.5). Covers what javac 17 emits: StringConcatFactory,
// LambdaMetafactory (metafactory/altMetafactory) and java.lang.runtime
// ObjectMethods (record equals/hashCode/toString).

pub enum CallSiteKind {
	concat
	lambda
	object_methods
}

pub struct LambdaData {
pub:
	iface      string
	sam        string
	impl_kind  u32
	impl_class string
	impl_name  string
	impl_desc  string
pub mut:
	captures []JavaValue
}

pub struct ObjectMethodsData {
pub:
	kind  string // 'equals' | 'hashCode' | 'toString'
	rc    &RuntimeClass
	comps []RecordComponent
}

pub struct CallSite {
pub:
	kind          CallSiteKind
	desc          MethodDesc
	recipe        string
	concat_consts []JavaValue
	lambda        ?LambdaData
	om            ?ObjectMethodsData
}

const mh_invoke_static = 6
const mh_new_invoke_special = 8

// bootstrap_callsite resolves the BootstrapMethods entry for a call site on
// first execution and caches the result.
fn (mut vm Vm) bootstrap_callsite(rc &RuntimeClass, bsm_idx u32, name string, desc MethodDesc) !&CallSite {
	jc := rc.class
	if int(bsm_idx) >= jc.bootstraps.len {
		return VmError{ kind: .linkage, message: 'bootstrap method index ${bsm_idx} out of range in ${rc.name}', offset: -1 }
	}
	bm := jc.bootstraps[bsm_idx]
	if int(bm.handle) >= jc.constants.len {
		return VmError{ kind: .linkage, message: 'bootstrap handle index out of range in ${rc.name}', offset: -1 }
	}
	h := jc.constants[bm.handle]
	if h.kind != .method_handle {
		return VmError{ kind: .linkage, message: 'bootstrap method handle is not a MethodHandle constant', offset: -1 }
	}
	key := '${h.cls}.${h.s}'
	match key {
		'java/lang/invoke/StringConcatFactory.makeConcatWithConstants' {
			return vm.bootstrap_string_concat(jc, bm, desc)!
		}
		'java/lang/invoke/StringConcatFactory.makeConcat' {
			mut recipe := []u8{}
			for _ in 0 .. desc.args.len {
				recipe << u8(1)
			}
			return &CallSite{ kind: .concat, desc: desc, recipe: recipe.bytestr(), concat_consts: []JavaValue{} }
		}
		'java/lang/invoke/LambdaMetafactory.metafactory',
		'java/lang/invoke/LambdaMetafactory.altMetafactory' {
			return vm.bootstrap_lambda(jc, bm, name, desc)!
		}
		'java/lang/runtime/ObjectMethods.bootstrap' {
			return vm.bootstrap_object_methods(rc, bm, name, desc)!
		}
		else {
			return VmError{ kind: .unsupported, message: 'bootstrap method ${key} is not supported', offset: -1 }
		}
	}
}

fn (mut vm Vm) bootstrap_string_concat(jc JavaClass, bm BootstrapMethod, desc MethodDesc) !&CallSite {
	if bm.args.len < 1 {
		return VmError{ kind: .linkage, message: 'makeConcatWithConstants requires a recipe argument', offset: -1 }
	}
	recipe_c := jc.constants[int(bm.args[0])]
	if recipe_c.kind !in [.utf8, .string] {
		return VmError{ kind: .linkage, message: 'concat recipe must be a string constant (kind ${recipe_c.kind})', offset: -1 }
	}
	mut consts := []JavaValue{}
	for i := 1; i < bm.args.len; i++ {
		c := jc.constants[int(bm.args[i])]
		match c.kind {
			.string { consts << reference_value(vm.intern_units(c.units)!) }
			.integer { consts << int_value_i64(c.i) }
			.long { consts << long_value(c.i) }
			.float { consts << float_value(f32(c.f)) }
			.double { consts << double_value(c.f) }
			.class { consts << reference_value(vm.class_mirror(c.s)!) }
			else {
				return VmError{ kind: .unsupported, message: 'unsupported concat constant kind ${c.kind}', offset: -1 }
			}
		}
	}
	return &CallSite{ kind: .concat, desc: desc, recipe: recipe_c.s, concat_consts: consts }
}

fn (mut vm Vm) bootstrap_lambda(jc JavaClass, bm BootstrapMethod, name string, desc MethodDesc) !&CallSite {
	if bm.args.len < 3 {
		return VmError{ kind: .linkage, message: 'LambdaMetafactory requires 3 static arguments', offset: -1 }
	}
	sam_c := jc.constants[int(bm.args[0])]
	impl_c := jc.constants[int(bm.args[1])]
	inst_c := jc.constants[int(bm.args[2])]
	if sam_c.kind != .method_type || impl_c.kind != .method_handle || inst_c.kind != .method_type {
		return VmError{ kind: .linkage, message: 'LambdaMetafactory static arguments malformed', offset: -1 }
	}
	lam := LambdaData{
		iface:      descriptor_internal_name(desc.ret)
		sam:        name
		impl_kind:  impl_c.a
		impl_class: impl_c.cls
		impl_name:  impl_c.s
		impl_desc:  impl_c.desc
	}
	return &CallSite{ kind: .lambda, desc: desc, lambda: lam }
}

fn (mut vm Vm) bootstrap_object_methods(rc &RuntimeClass, bm BootstrapMethod, name string, desc MethodDesc) !&CallSite {
	_ = desc
	if bm.args.len < 2 {
		return VmError{ kind: .linkage, message: 'ObjectMethods.bootstrap requires class and names arguments', offset: -1 }
	}
	cls_c := rc.class.constants[int(bm.args[0])]
	names_c := rc.class.constants[int(bm.args[1])]
	if cls_c.kind != .class || names_c.kind !in [.utf8, .string] {
		return VmError{ kind: .linkage, message: 'ObjectMethods.bootstrap arguments malformed (arg0 kind ${cls_c.kind}, arg1 kind ${names_c.kind})', offset: -1 }
	}
	rec_rc := vm.resolve_class(cls_c.s)!
	mut comps := []RecordComponent{}
	if rec_rc.class.record_components.len > 0 {
		comps = rec_rc.class.record_components.clone()
	} else {
		parts := names_c.s.split(';')
		for p in parts {
			p_trim := p.trim_space()
			if p_trim.len == 0 {
				continue
			}
			// find field descriptor
			mut d := ''
			for f in rec_rc.class.fields {
				if f.name == p_trim {
					d = f.descriptor
					break
				}
			}
			if d.len == 0 {
				return VmError{ kind: .linkage, message: 'record component ${p_trim} not found in ${rec_rc.name}', offset: -1 }
			}
			comps << RecordComponent{ name: p_trim, descriptor: d }
		}
	}
	om := ObjectMethodsData{ kind: name, rc: rec_rc, comps: comps }
	return &CallSite{ kind: .object_methods, om: om }
}

// execute_indy runs an invokedynamic site: resolves/caches the CallSite then
// applies its target to the stack arguments.
pub fn (mut vm Vm) execute_indy(rc &RuntimeClass, method_key string, at int, c Constant, args []JavaValue, mut ts &ThreadState) !JavaValue {
	desc := parse_method_descriptor(c.desc)!
	key := '${rc.name}#${method_key}#${at}'
	vm.inner.callsites_sync.lock()
	mut site := ?&CallSite(none)
	site = vm.inner.call_sites[key] or { none }
	vm.inner.callsites_sync.unlock()
	if s := site {
		return vm.run_callsite(s, args, mut ts)
	}
	s := vm.bootstrap_callsite(rc, c.a, c.s, desc)!
	vm.inner.callsites_sync.lock()
	vm.inner.call_sites[key] = s
	vm.inner.callsites_sync.unlock()
	return vm.run_callsite(s, args, mut ts)
}

fn (mut vm Vm) run_callsite(site &CallSite, args []JavaValue, mut ts &ThreadState) !JavaValue {
	match site.kind {
		.concat {
			units := vm.build_concat(site, args, mut ts)!
			return reference_value(vm.intern_units(units)!)
		}
		.lambda {
			lam := site.lambda or {
				return VmError{ kind: .unsupported, message: 'lambda call site missing data', offset: -1 }
			}
			return vm.alloc_lambda(lam, args)
		}
		.object_methods {
			return vm.execute_object_methods(site, args, mut ts)
		}
	}
}

fn (mut vm Vm) build_concat(site &CallSite, args []JavaValue, mut ts &ThreadState) ![]u16 {
	mut units := []u16{}
	mut ai := 0
	mut ci := 0
	recipe := site.recipe.bytes()
	mut i := 0
	for i < recipe.len {
		b := recipe[i]
		if b == 1 {
			// every \u0001 is a dynamic argument; javac never emits literal
			// \u0001/\u0002 in the recipe (it rewrites them as \u0002 constants)
			if ai >= args.len || ai >= site.desc.arg_kinds.len {
				return VmError{ kind: .linkage, message: 'concat recipe consumes more arguments than provided', offset: -1 }
			}
			s := vm.concat_arg_string(args[ai], site.desc.arg_kinds[ai], mut ts)!
			ai++
			units << string_to_units(s)
			i++
		} else if b == 2 {
			if ci >= site.concat_consts.len {
				return VmError{ kind: .linkage, message: 'concat recipe consumes more constants than provided', offset: -1 }
			}
			cv := site.concat_consts[ci]
			ci++
			if cv.kind == .reference {
				units << vm.string_units(cv.ref)!
			} else {
				units << string_to_units(vm.concat_arg_string(cv, .int, mut ts)!)
			}
			i++
		} else {
			// literal: copy the UTF-8 character
			mut n := 1
			if b >= 0xF0 {
				n = 4
			} else if b >= 0xE0 {
				n = 3
			} else if b >= 0xC0 {
				n = 2
			}
			mut end := i + n
			if end > recipe.len {
				end = recipe.len
			}
			units << string_to_units(recipe[i..end].bytestr())
			i = end
		}
	}
	return units
}

// concat_arg_string converts an argument per its static type (JLS 5.1.3
// string conversion): String.valueOf semantics for references.
pub fn (mut vm Vm) concat_arg_string(v JavaValue, k ValueKind, mut ts &ThreadState) !string {
	match k {
		.int, .byte, .short { return v.i.str() }
		.long { return v.i.str() }
		.boolean { return if v.i != 0 { 'true' } else { 'false' } }
		.char {
			return units_to_string([]u16{len: 1, init: u16(v.i)})
		}
		.float { return java_float_str(f32(v.f)) }
		.double { return java_double_str(v.f) }
		.reference {
			if is_null(v) {
				return 'null'
			}
			return vm.java_tostring_value(v.ref, mut ts)!
		}
		else { return 'null' }
	}
}

// alloc_lambda creates a fresh lambda object per indy execution.
pub fn (mut vm Vm) alloc_lambda(lam LambdaData, captures []JavaValue) !JavaValue {
	_ = vm.resolve_class(lam.iface)! // ensure the interface exists (synth ok)
	ref := vm.alloc_instance(lam.iface, 0)!
	mut o := vm.heap(ref)!
	mut l2 := lam
	l2.captures = captures
	o.lambda = l2
	return reference_value(ref)
}

// call_lambda invokes the lambda implementation. impl_kind mirrors the
// MethodHandle reference kind: 6 static, 8 newInvokeSpecial, 5/7/9 receiver
// in first SAM argument.
pub fn (mut vm Vm) call_lambda(lam LambdaData, args []JavaValue, mut ts &ThreadState) !JavaValue {
	match lam.impl_kind {
		mh_invoke_static {
			mut all := lam.captures.clone()
			all << ...args
			return vm.invoke_static_by_name(lam.impl_class, lam.impl_name, lam.impl_desc, all, mut ts)
		}
		mh_new_invoke_special {
			rc := vm.resolve_class(lam.impl_class)!
			ref := vm.alloc_instance(lam.impl_class, rc.layout.len)!
			mut all := lam.captures.clone()
			all << ...args
			vm.invoke_special_by_name(rc, vm.resolve_class(lam.impl_class)!, '<init>', lam.impl_desc, ref, all, mut ts)!
			return reference_value(ref)
		}
		else {
			// instance impl: the receiver is either captured (method ref on a
			// captured object, e.g. `sb::append`) or the SAM's first argument
			// (unbound receiver, e.g. `String::concat`)
			if lam.captures.len > 0 {
				if is_null(lam.captures[0]) {
					return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'lambda receiver is null')
				}
				recv := lam.captures[0].ref
				mut all := lam.captures[1..].clone()
				all << ...args
				return vm.invoke_instance_by_name(lam.impl_class, lam.impl_name, lam.impl_desc, recv, all, mut ts)
			}
			if args.len == 0 {
				return VmError{ kind: .runtime, message: 'lambda implementation expects a receiver argument', offset: -1 }
			}
			if is_null(args[0]) {
				return vm.throw_java(mut ts, 'java/lang/NullPointerException', 'lambda receiver is null')
			}
			recv := args[0].ref
			mut all := args[1..].clone()
			return vm.invoke_instance_by_name(lam.impl_class, lam.impl_name, lam.impl_desc, recv, all, mut ts)
		}
	}
}

// invoke_static_by_name resolves and calls a static method by name.
pub fn (mut vm Vm) invoke_static_by_name(cls string, name string, desc string, args []JavaValue, mut ts &ThreadState) !JavaValue {
	rc := vm.resolve_class(cls)!
	t := vm.resolve_static_method(rc, name, desc) or {
		if nf := vm.lookup_native_chain(rc, name, desc) {
			return vm.call_native_fn(nf, null_ref, args, mut ts)
		}
		return err
	}
	return vm.call_target(t, null_ref, args, mut ts)
}

// invoke_instance_by_name resolves and calls an instance method by name.
pub fn (mut vm Vm) invoke_instance_by_name(cls string, name string, desc string, recv ObjectRef, args []JavaValue, mut ts &ThreadState) !JavaValue {
	rc := vm.resolve_class(cls)!
	t := vm.resolve_method(rc, name, desc) or {
		if nf := vm.lookup_native_chain(rc, name, desc) {
			return vm.call_native_fn(nf, recv, args, mut ts)
		}
		return err
	}
	return vm.call_target(t, recv, args, mut ts)
}

// execute_object_methods performs record equals/hashCode/toString.
fn (mut vm Vm) execute_object_methods(site &CallSite, args []JavaValue, mut ts &ThreadState) !JavaValue {
	om := site.om or { return VmError{ kind: .runtime, message: 'ObjectMethods call site missing data', offset: -1 } }
	match om.kind {
		'equals' {
			if args.len < 2 {
				return VmError{ kind: .runtime, message: 'record equals expects receiver and argument', offset: -1 }
			}
			recv := args[0].ref
			other := args[1].ref
			if recv.id == other.id {
				return bool_value(true)
			}
			if is_null(args[1]) {
				return bool_value(false)
			}
			for comp in om.comps {
				a := vm.get_component(om.rc, recv, comp)!
				b := vm.get_component(om.rc, other, comp)!
				if !vm.component_equals(comp.descriptor, a, b, mut ts)! {
					return bool_value(false)
				}
			}
			return bool_value(true)
		}
		'hashCode' {
			mut h := 0
			for comp in om.comps {
				v := vm.get_component(om.rc, args[0].ref, comp)!
				hv := vm.java_hash_value(comp.descriptor, v, mut ts)!
				h = jint(31 * h + hv)
			}
			return int_value_i64(h)
		}
		'toString' {
			mut units := []u16{}
			units << string_to_units('${simple_name(om.rc.name)}[')
			for i, comp in om.comps {
				if i > 0 {
					units << string_to_units(', ')
				}
				units << string_to_units('${comp.name}=')
				v := vm.get_component(om.rc, args[0].ref, comp)!
				units << string_to_units(vm.concat_arg_string(v, record_kind(comp), mut ts)!)
			}
			units << string_to_units(']')
			return reference_value(vm.intern_units(units)!)
		}
		else {
			return VmError{ kind: .unsupported, message: 'ObjectMethods kind ${om.kind} not supported', offset: -1 }
		}
	}
}

pub fn simple_name(name string) string {
	for i := name.len - 1; i >= 0; i-- {
		if name[i] == `/` {
			return name[i + 1..]
		}
	}
	return name
}

fn record_kind(comp RecordComponent) ValueKind {
	return field_descriptor_kind(comp.descriptor) or { ValueKind.reference }
}

fn (mut vm Vm) get_component(rc &RuntimeClass, r ObjectRef, comp RecordComponent) !JavaValue {
	o := vm.heap(r)!
	slot := rc.field_slot['${comp.name}:${comp.descriptor}'] or {
		return VmError{ kind: .runtime, message: 'record component slot missing for ${comp.name}', offset: -1 }
	}
	return o.slots[slot]
}
