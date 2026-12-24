module core

import sync

// Runtime class representation: parsed JavaClass + resolved hierarchy, field
// slot layouts, static storage and the per-class initialization state machine
// (JVMS 5.5).

pub enum InitState {
	not_started
	in_progress
	done
	erroneous
}

pub struct LayoutEntry {
pub:
	name string
	desc string
	kind ValueKind
}

pub struct MethodTarget {
pub:
	rc &RuntimeClass
	m  &MethodInfo
}

pub struct FieldTarget {
pub mut:
	rc        &RuntimeClass
	slot      int
	is_static bool
	desc      string
}

// ResolvedCpEntry is the per-constant-pool-index resolution cache. Entries
// are built once (immutable after publish) and swapped into
// RuntimeClass.resolved[idx] — concurrent duplicate fills are benign
// last-write-wins with equivalent content.
pub enum CpResolvedKind {
	field
	static_field
	method
	string_const
	class_mirror
}

pub struct InlineCache {
pub:
	recv   &RuntimeClass
	target MethodTarget
}

pub struct ResolvedCpEntry {
pub mut:
	kind     CpResolvedKind
	ft       ?FieldTarget  // field / static_field
	mt       ?MethodTarget // method (named-class target)
	mic      ?&InlineCache // monomorphic inline cache for virtual dispatch
	val      ?ObjectRef    // string_const / class_mirror
	md       ?MethodDesc   // parsed descriptor of the referenced method
	ret_kind ?ValueKind
	nrc      ?&RuntimeClass // named class of a method reference
	name     string
	desc     string
}

@[heap]
pub struct RuntimeClass {
pub mut:
	name           string
	defining_loader u64
	class          JavaClass
	superc         ?&RuntimeClass
	interfaces     []&RuntimeClass
	layout         []LayoutEntry
	field_slot     map[string]int
	static_layout  []LayoutEntry
	static_slot    map[string]int
	statics        []JavaValue
	methods_by_key map[string]&MethodInfo
	is_interface   bool
	is_abstract    bool
	synthetic      bool
	state          InitState = .not_started
	init_thread    u64
	err            ?ObjectRef
	init_lock      &sync.Mutex
	init_cond      &sync.Cond
	mirror         ObjectRef
	resolved       []&ResolvedCpEntry
}

// has_default_methods reports whether the class declares default methods.
pub fn (rc &RuntimeClass) has_default_methods() bool {
	for m in rc.class.methods {
		if m.access & acc_static == 0 && m.access & acc_private == 0 && m.access & acc_abstract == 0
			&& m.code.len > 0 {
			return true
		}
	}
	return false
}

// build_runtime_class resolves super + interfaces recursively and computes
// field layouts. Must be called without VM locks held (allocates the mirror).
fn (mut vm Vm) build_runtime_class(mut jc JavaClass) !&RuntimeClass {
	mut superc := ?&RuntimeClass(none)
	if jc.super_name.len > 0 {
		superc = vm.resolve_class_for(jc.defining_loader, jc.super_name)!
	} else if jc.name != 'java/lang/Object' {
		superc = vm.resolve_class_for(jc.defining_loader, 'java/lang/Object')!
	}
	mut ifaces := []&RuntimeClass{}
	for iname in jc.interfaces {
		ifaces << vm.resolve_class_for(jc.defining_loader, iname)!
	}
	mut layout := []LayoutEntry{}
	mut field_slot := map[string]int{}
	if s := superc {
		layout = s.layout.clone()
		for k, v in s.field_slot {
			field_slot[k] = v
		}
	}
	for f in jc.fields {
		if f.access & acc_static != 0 {
			continue
		}
		key := '${f.name}:${f.descriptor}'
		if key in field_slot {
			continue // own field shadows inherited same-signature entry
		}
		field_slot[key] = layout.len
		layout << LayoutEntry{ name: f.name, desc: f.descriptor, kind: f.kind }
	}
	mut slayout := []LayoutEntry{}
	mut sslot := map[string]int{}
	for f in jc.fields {
		if f.access & acc_static == 0 {
			continue
		}
		key := '${f.name}:${f.descriptor}'
		if key in sslot {
			continue
		}
		sslot[key] = slayout.len
		slayout << LayoutEntry{ name: f.name, desc: f.descriptor, kind: f.kind }
	}
	mut methods_by_key := map[string]&MethodInfo{}
	for i, _ in jc.methods {
		m := &jc.methods[i]
		methods_by_key['${m.name}:${m.descriptor}'] = m
	}
	ilock := sync.new_mutex()
	mut rc := &RuntimeClass{
		name:           jc.name
		defining_loader: jc.defining_loader
		class:          jc
		superc:         superc
		interfaces:     ifaces
		layout:         layout
		field_slot:     field_slot
		static_layout:  slayout
		static_slot:    sslot
		statics:        []JavaValue{len: slayout.len, init: zero_value(.int)}
		methods_by_key: methods_by_key
		is_interface:   jc.access & acc_interface != 0
		is_abstract:    jc.access & acc_abstract != 0
		synthetic:      jc.synthetic
		init_lock:      ilock
		init_cond:      sync.new_cond(ilock)
		mirror:         vm.alloc_class_mirror(jc.name)!
		resolved:       []&ResolvedCpEntry{len: jc.constants.len, init: unsafe { nil }}
	}
	return rc
}

// loader_init registers a java ClassLoader instance: builds the V-side
// loader from `paths` with `parent_inst` (a ClassLoader instance or null)
// as its delegation parent.
pub fn (mut vm Vm) loader_init(inst ObjectRef, paths_val JavaValue, parent_inst JavaValue) ! {
	mut path_list := []string{}
	if !is_null(paths_val) {
		ao := vm.heap(paths_val.ref)!
		for e in ao.arr {
			if is_null(e) {
				continue
			}
			path_list << vm.string_of(e)!
		}
	}
	mut l := new_loader(path_list)!
	if !is_null(parent_inst) {
		vm.inner.juc_sync.lock()
		mut p := ?&ClassLoader(none)
		if found := vm.inner.loaders[parent_inst.ref.id] {
			p = found
		}
		vm.inner.juc_sync.unlock()
		if mut pp := p {
			l.parent = pp
		}
	}
	vm.inner.juc_sync.lock()
	vm.inner.loaders[inst.id] = l
	if !is_null(parent_inst) {
		vm.inner.loader_parent[inst.id] = parent_inst.ref
	}
	vm.inner.juc_sync.unlock()
}

// loader_for returns the V-side loader registered for a java ClassLoader
// instance id (0 = the platform loader; no instance).
pub fn (vm &Vm) loader_for(id u64) ?&ClassLoader {
	if id == 0 {
		return none
	}
	vm.inner.juc_sync.lock()
	defer {
		vm.inner.juc_sync.unlock()
	}
	if l := vm.inner.loaders[id] {
		return l
	}
	return none
}

// define_class_for_loader parses, verifies and registers class bytes under a
// loader-private namespace key (L<id>:<name>). The RuntimeClass keeps its
// plain name so mirrors and descriptors are unaffected.
pub fn (mut vm Vm) define_class_for_loader(defining u64, name string, data []u8) !&RuntimeClass {
	mut jc := parse_class(data)!
	if jc.name != name {
		return VmError{ kind: .linkage, message: 'defined name ${jc.name} differs from requested ${name}', offset: -1 }
	}
	jc.defining_loader = defining
	rc := vm.build_runtime_class(mut jc)!
	key := 'L${defining}:${name}'
	vm.inner.classes_sync.lock()
	vm.inner.classes[key] = rc
	vm.inner.classes_sync.unlock()
	if vm.inner.config.verify {
		vm.verify_class(rc) or {
			vm.inner.classes_sync.lock()
			vm.inner.classes.delete(key)
			vm.inner.classes_sync.unlock()
			return err
		}
	}
	return rc
}

// resolve_class_for resolves a class reference made from code defined by
// loader `defining`. Parent-first: the shared (platform) namespace wins if
// it already has the class; otherwise the loader's private namespace, then
// its bytes, then the global pipeline. defining == 0 or the gate disabled
// degrade to the plain global resolution.
pub fn (mut vm Vm) resolve_class_for(defining u64, name string) !&RuntimeClass {
	if defining == 0 || !vm.inner.config.per_loader_namespaces {
		return vm.resolve_class(name)
	}
	vm.inner.classes_sync.rlock()
	if rc := vm.inner.classes[name] {
		vm.inner.classes_sync.runlock()
		return rc
	}
	key := 'L${defining}:${name}'
	if rc := vm.inner.classes[key] {
		vm.inner.classes_sync.runlock()
		return rc
	}
	vm.inner.classes_sync.runlock()
	if mut l := vm.loader_for(defining) {
		data := l.load_bytes(name) or {
			return vm.resolve_class(name)
		}
		return vm.define_class_for_loader(defining, name, data)
	}
	return vm.resolve_class(name)
}

// class_mirror_for returns the Class mirror of a class in the namespace of
// loader `defining` (0 = platform/global). Mirrors are per-RuntimeClass, so
// same-named classes in different namespaces get distinct Class objects.
pub fn (mut vm Vm) class_mirror_for(defining u64, name string) !ObjectRef {
	if defining != 0 && vm.inner.config.per_loader_namespaces {
		vm.inner.classes_sync.rlock()
		if g := vm.inner.classes['L${defining}:${name}'] {
			vm.inner.classes_sync.runlock()
			return g.mirror
		}
		vm.inner.classes_sync.runlock()
	}
	return vm.class_mirror(name)!
}

// resolve_class_relaxed finds a class by name across the global namespace
// and all loader namespaces (object-class lookups without loader context).
pub fn (mut vm Vm) resolve_class_relaxed(name string) !&RuntimeClass {
	vm.inner.classes_sync.rlock()
	if rc := vm.inner.classes[name] {
		vm.inner.classes_sync.runlock()
		return rc
	}
	for id, _ in vm.inner.loaders {
		if rc := vm.inner.classes['L${id}:${name}'] {
			vm.inner.classes_sync.runlock()
			return rc
		}
	}
	vm.inner.classes_sync.runlock()
	return vm.resolve_class(name)
}

// resolve_class returns the runtime class, loading and linking on first use.
// Never runs interpreter code; initialization happens in ensure_initialized.
pub fn (mut vm Vm) resolve_class(name string) !&RuntimeClass {
	if name.starts_with('[') {
		// array classes: build a minimal runtime record once (element methods
		// and mirrors work; no bytecode exists for them)
		vm.inner.classes_sync.rlock()
		if rc := vm.inner.classes[name] {
			vm.inner.classes_sync.runlock()
			return rc
		}
		vm.inner.classes_sync.runlock()
		mut jc := JavaClass{
			name:       name
			super_name: 'java/lang/Object'
			access:     acc_public | acc_final
			major:      61
			synthetic:  true
			interfaces: ['java/lang/Cloneable', 'java/io/Serializable']
		}
		rc := vm.build_runtime_class(mut jc)!
		vm.inner.classes_sync.lock()
		defer {
			vm.inner.classes_sync.unlock()
		}
		if existing := vm.inner.classes[name] {
			return existing
		}
		vm.inner.classes[name] = rc
		return rc
	}
	vm.inner.classes_sync.rlock()
	if rc := vm.inner.classes[name] {
		vm.inner.classes_sync.runlock()
		return rc
	}
	vm.inner.classes_sync.runlock()

	if vm.known_synth_class(name) {
		if rc := vm.synth_runtime_class(name) {
			return rc
		}
	}

	data := vm.inner.loader.load_bytes(name)!
	mut jc := parse_class(data)!
	rc := vm.build_runtime_class(mut jc)!
	if rc.name != name {
		return VmError{ kind: .linkage, message: 'defined name ${rc.name} differs from requested ${name}', offset: -1 }
	}
	// register BEFORE verifying: the verifier resolves referenced classes, and
	// register-first breaks A↔B reference cycles (a cycle member found in the
	// map returns immediately without re-verification). On verify failure the
	// entry is rolled back.
	vm.inner.classes_sync.lock()
	if existing := vm.inner.classes[name] {
		vm.inner.classes_sync.unlock()
		return existing // another thread won the race
	}
	vm.inner.classes[name] = rc
	vm.inner.classes_sync.unlock()
	if vm.inner.config.verify {
		vm.verify_class(rc) or {
			vm.inner.classes_sync.lock()
			vm.inner.classes.delete(name)
			vm.inner.classes_sync.unlock()
			return err
		}
	}
	return rc
}

// define_class registers pre-parsed bytes under an explicit name.
pub fn (mut vm Vm) define_class(name string, data []u8) ! {
	mut jc := parse_class(data)!
	if jc.name != name {
		return VmError{ kind: .linkage, message: 'defined name ${name} differs from class name ${jc.name}', offset: -1 }
	}
	rc := vm.build_runtime_class(mut jc)!
	vm.inner.classes_sync.lock()
	defer {
		vm.inner.classes_sync.unlock()
	}
	vm.inner.classes[name] = rc
	vm.inner.loader.add_bytes(name, data)
}

// --------------------------------------------------------------------------
// Resolution (JVMS 5.4.3)
// --------------------------------------------------------------------------

// resolve_method walks the class chain, then interfaces (default methods),
// then Object. Returns the first exact name+descriptor match.
pub fn (mut vm Vm) resolve_method(rc &RuntimeClass, name string, desc string) !MethodTarget {
	if mt := vm.resolve_method_in_chain(rc, name, desc) {
		return mt
	}
	// chain exhausted: maximally-specific default methods, BFS over the
	// interfaces of the ORIGINAL class
	mut found := ?MethodTarget(none)
	mut queue := []&RuntimeClass{}
	for i in 0 .. rc.interfaces.len {
		queue << rc.interfaces[i]
	}
	for queue.len > 0 {
		ifc := queue[0]
		queue = queue[1..]
		if m := ifc.methods_by_key['${name}:${desc}'] {
			if m.access & acc_abstract == 0 {
				if f := found {
					if f.rc != ifc {
						return VmError{ kind: .linkage, message: 'ambiguous default method ${name}${desc}', offset: -1 }
					}
				} else {
					found = MethodTarget{ rc: ifc, m: m }
				}
			}
		}
		for i in 0 .. ifc.interfaces.len {
			queue << ifc.interfaces[i]
		}
	}
	if f := found {
		return f
	}
	if rc.name != 'java/lang/Object' {
		obj := vm.resolve_class('java/lang/Object')!
		if m := obj.methods_by_key['${name}:${desc}'] {
			return MethodTarget{ rc: obj, m: m }
		}
	}
	return VmError{ kind: .linkage, message: 'method not found: ${rc.name}.${name}${desc}', offset: -1 }
}

fn (mut vm Vm) resolve_method_in_chain(cur &RuntimeClass, name string, desc string) !MethodTarget {
	if m := cur.methods_by_key['${name}:${desc}'] {
		return MethodTarget{ rc: cur, m: m }
	}
	if s := cur.superc {
		return vm.resolve_method_in_chain(s, name, desc)
	}
	return VmError{ kind: .linkage, message: 'method not found: ${cur.name}.${name}${desc}', offset: -1 }
}

// resolve_interface_method per JVMS 5.4.3.4.
pub fn (mut vm Vm) resolve_interface_method(rc &RuntimeClass, name string, desc string) !MethodTarget {
	if m := rc.methods_by_key['${name}:${desc}'] {
		return MethodTarget{ rc: rc, m: m }
	}
	mut queue := []&RuntimeClass{}
	for i in 0 .. rc.interfaces.len {
		queue << rc.interfaces[i]
	}
	for queue.len > 0 {
		ifc := queue[0]
		queue = queue[1..]
		if m := ifc.methods_by_key['${name}:${desc}'] {
			return MethodTarget{ rc: ifc, m: m }
		}
		for i in 0 .. ifc.interfaces.len {
			queue << ifc.interfaces[i]
		}
	}
	obj := vm.resolve_class('java/lang/Object')!
	if m := obj.methods_by_key['${name}:${desc}'] {
		return MethodTarget{ rc: obj, m: m }
	}
	return VmError{ kind: .linkage, message: 'interface method not found: ${rc.name}.${name}${desc}', offset: -1 }
}

// resolve_static_method finds a static method in the chain.
pub fn (mut vm Vm) resolve_static_method(rc &RuntimeClass, name string, desc string) !MethodTarget {
	if m := rc.methods_by_key['${name}:${desc}'] {
		if m.access & acc_static != 0 {
			return MethodTarget{ rc: rc, m: m }
		}
	}
	if s := rc.superc {
		return vm.resolve_static_method(s, name, desc)
	}
	return VmError{ kind: .linkage, message: 'static method not found: ${rc.name}.${name}${desc}', offset: -1 }
}

// resolve_field per JVMS 5.4.3.2: class, then interfaces (recursively), then
// superclass chain.
pub fn (mut vm Vm) resolve_field(rc &RuntimeClass, name string, desc string) !FieldTarget {
	key := '${name}:${desc}'
	if slot := rc.field_slot[key] {
		return FieldTarget{ rc: rc, slot: slot, is_static: false, desc: desc }
	}
	if slot := rc.static_slot[key] {
		return FieldTarget{ rc: rc, slot: slot, is_static: true, desc: desc }
	}
	mut queue := []&RuntimeClass{}
	for i in 0 .. rc.interfaces.len {
		queue << rc.interfaces[i]
	}
	for queue.len > 0 {
		ifc := queue[0]
		queue = queue[1..]
		if slot := ifc.field_slot[key] {
			return FieldTarget{ rc: ifc, slot: slot, is_static: false }
		}
		if slot := ifc.static_slot[key] {
			return FieldTarget{ rc: ifc, slot: slot, is_static: true }
		}
		for i in 0 .. ifc.interfaces.len {
			queue << ifc.interfaces[i]
		}
	}
	if s := rc.superc {
		return vm.resolve_field(s, name, desc)
	}
	return VmError{ kind: .linkage, message: 'field not found: ${rc.name}.${name} ${desc}', offset: -1 }
}

// --------------------------------------------------------------------------
// Initialization (JVMS 5.5)
// --------------------------------------------------------------------------

// ensure_initialized runs <clinit> on first active use. Java exceptions
// during init mark the class erroneous and are rethrown to all waiters.
// ensure_initialized_named resolves the class (all superclasses/interfaces
// are registered by resolve_class) and delegates — gives callers a mutable
// binding derived from a map lookup rather than an immutable reference.
// The lookup lock is released BEFORE delegation: ensure_initialized runs
// <clinit>, which resolves classes (rlock is not recursive on Windows).
pub fn (mut vm Vm) ensure_initialized_named(name string, mut ts &ThreadState) ! {
	vm.inner.classes_sync.rlock()
	mut rc := vm.inner.classes[name] or {
		vm.inner.classes_sync.runlock()
		return VmError{ kind: .linkage, message: 'class not found: ${name}', offset: -1 }
	}
	vm.inner.classes_sync.runlock()
	vm.ensure_initialized(mut rc, mut ts)!
}

// ensure_initialized runs <clinit> on first active use (JVMS 5.5). The
// done-state fast check skips the lock on every steady-state static access;
// all transition paths below remain fully locked.
pub fn (mut vm Vm) ensure_initialized(mut rc &RuntimeClass, mut ts &ThreadState) ! {
	if rc.state == .done {
		return
	}
	rc.init_lock.lock()
	for rc.state == .in_progress && rc.init_thread != ts.id {
		rc.init_cond.wait()
	}
	if rc.state == .done {
		rc.init_lock.unlock()
		return
	}
	if rc.state == .erroneous {
		e := rc.err or { ObjectRef{ id: 0 } }
		rc.init_lock.unlock()
		return VmError{ kind: .java_throw, message: 'class ${rc.name} failed initialization', exception: e, offset: -1 }
	}
	if rc.state == .in_progress && rc.init_thread == ts.id {
		rc.init_lock.unlock()
		return // reentrant init (circularity) — proceed
	}
	rc.state = .in_progress
	rc.init_thread = ts.id
	rc.init_lock.unlock()

	mut result := ?IError(none)
	vm.initialize_class_body(mut rc, mut ts) or { result = err }

	rc.init_lock.lock()
	if e := result {
		rc.state = .erroneous
		if e is VmError {
			ve := e as VmError
			if ve.is_java() {
				rc.err = ve.exception
			} else {
				rc.err = ObjectRef{ id: 0 }
			}
		} else {
			rc.err = ObjectRef{ id: 0 }
		}
		rc.init_cond.broadcast()
		rc.init_lock.unlock()
		return e
	}
	rc.state = .done
	rc.init_cond.broadcast()
	rc.init_lock.unlock()
}

fn (mut vm Vm) initialize_class_body(mut rc &RuntimeClass, mut ts &ThreadState) ! {
	// superclass first
	if s := rc.superc {
		vm.ensure_initialized_named(s.name, mut ts)!
	}
	// superinterfaces declaring default methods
	for ifc in rc.interfaces {
		if ifc.has_default_methods() {
			vm.ensure_initialized_named(ifc.name, mut ts)!
		}
	}
	// ConstantValue statics
	for f in rc.class.fields {
		if f.access & acc_static != 0 && f.has_const {
			slot := rc.static_slot['${f.name}:${f.descriptor}'] or { continue }
			v := vm.cp_constant_value(rc.class, f.const_cp)!
			rc.statics[slot] = v
		}
	}
	// builtin static prefill hook (synthesized JDK classes)
	if hook := vm.inner.init_hooks[rc.name] {
		hook(mut vm, mut rc)!
	}
	// <clinit>
	if m := rc.methods_by_key['<clinit>:()V'] {
		vm.call_target(MethodTarget{ rc: rc, m: m }, null_ref, [], mut ts)!
	}
}

// cp_constant_value resolves a ConstantValue index to a JavaValue (strings
// interned on demand).
pub fn (mut vm Vm) cp_constant_value(jc JavaClass, idx u16) !JavaValue {
	if int(idx) >= jc.constants.len {
		return VmError{ kind: .format, message: 'ConstantValue index out of range', offset: -1 }
	}
	c := jc.constants[idx]
	match c.kind {
		.integer { return int_value_i64(c.i) }
		.long { return long_value(c.i) }
		.float { return float_value(f32(c.f)) }
		.double { return double_value(c.f) }
		.string { return reference_value(vm.intern_units(c.units)!) }
		else {
			return VmError{ kind: .format, message: 'bad ConstantValue kind ${c.kind}', offset: -1 }
		}
	}
}

fn (mut vm Vm) known_synth_class(name string) bool {
	return name in vm.inner.synth_by_name
}

// synth_runtime_class builds (once) the runtime class for a synthesized JDK
// type and registers it in vm.inner.classes.
pub fn (mut vm Vm) synth_runtime_class(name string) !&RuntimeClass {
	vm.inner.classes_sync.rlock()
	if rc := vm.inner.classes[name] {
		vm.inner.classes_sync.runlock()
		return rc
	}
	vm.inner.classes_sync.runlock()
	if c := vm.inner.synth_by_name[name] {
		return vm.build_jdk_class(c)
	}
	return VmError{ kind: .linkage, message: 'class not found: ${name}', offset: -1 }
}

// build_jdk_class materializes a registered JdkClass into a runtime class.
fn (mut vm Vm) build_jdk_class(c &JdkClass) !&RuntimeClass {
	mut jc := JavaClass{ name: c.name, super_name: c.super_c, major: 61, synthetic: true }
	if c.is_iface {
		jc.access = acc_public | acc_interface | acc_abstract
	} else {
		jc.access = acc_public | acc_super
	}
	for f in c.fields {
		kind := field_descriptor_kind(f.desc) or { ValueKind.reference }
		access := if f.is_static { acc_public | acc_static } else { acc_public }
		jc.fields << FieldInfo{ access: access, name: f.name, descriptor: f.desc, kind: kind }
	}
	// enum constants: one static field per name plus the $VALUES array;
	// a hook allocates the instances (name+ordinal slots) at class init
	if c.enum_names.len > 0 {
		for ename in c.enum_names {
			jc.fields << FieldInfo{ access: acc_public | acc_static, name: ename, descriptor: 'L' + c.name + ';', kind: .reference }
		}
		jc.fields << FieldInfo{ access: acc_public | acc_static, name: '$VALUES', descriptor: '[L' + c.name + ';', kind: .reference }
	}
	for sname, sv in c.statics {
		mut declared := false
		for f in jc.fields {
			if f.name == sname {
				declared = true
			}
		}
		if declared {
			continue
		}
		desc := match sv.kind {
			.int { "I" }
			.long { "J" }
			.double { "D" }
			.float { "F" }
			.short { "S" }
			.byte { "B" }
			.char { "C" }
			.boolean { "Z" }
			else { 'Ljava/lang/Object;' }
		}
		jc.fields << FieldInfo{ access: acc_public | acc_static, name: sname, descriptor: desc, kind: sv.kind }
	}
	jc.interfaces = c.ifaces.clone()
	// declare a synthetic MethodInfo per native so reflection and method
	// resolution see registered natives as real members (declared at the
	// registering class; a subclass's own entry shadows a superclass stub).
	// Instance natives carry no acc_static: invokevirtual targets them by
	// receiver, and the invokestatic check relaxes for code-less methods.
	for jm in c.methods {
		md := parse_method_descriptor(jm.desc) or { continue }
		jc.methods << MethodInfo{
			access:     acc_public | acc_native
			name:       jm.name
			descriptor: jm.desc
			desc:       md
			native_fn:  jm.f
		}
	}
	if c.enum_names.len > 0 {
		values_desc := '()[L' + c.name + ';'
		vm.register_native(c.name, 'values', values_desc,
			fn [c] (mut vm Vm, mut _ctx NativeContext, _args []JavaValue) !JavaValue {
				vref := vm.get_static(c.name, '$VALUES')!
				vo := vm.heap(vref.ref)!
				arr := vm.alloc_array(.reference, '[L' + c.name + ';', vo.arr.len)!
				mut ao := vm.heap(arr)!
				for i, e in vo.arr {
					ao.arr[i] = e
				}
				return reference_value(arr)
			})
		valueof_desc := '(Ljava/lang/String;)L' + c.name + ';'
		vm.register_native(c.name, 'valueOf', valueof_desc,
			fn [c] (mut vm Vm, mut ctx NativeContext, args []JavaValue) !JavaValue {
				s := vm.string_of(args[0])!
				erc := vm.resolve_class(c.name)!
				key := s + ':L' + c.name + ';'
				slot := erc.static_slot[key] or {
					return vm.throw_java(mut ctx.thread, 'java/lang/IllegalArgumentException', 'No enum constant ' + c.name + '.' + s)
				}
				return erc.statics[slot]
			})
		vm.inner.init_hooks[c.name] = fn [c] (mut vm Vm, mut rc &RuntimeClass) ! {
			mut refs := []JavaValue{}
			for i, ename in c.enum_names {
				eref := vm.alloc_instance(c.name, int(rc.layout.len))!
				erc := vm.resolve_class(c.name)!
				vm.set_inst_slot(erc, eref, 'name:Ljava/lang/String;', reference_value(vm.alloc_string_uninterned(string_to_units(ename))!))!
				vm.set_inst_slot(erc, eref, 'ordinal:I', int_value_i64(i64(i)))!
				vm.set_static_slot_rc(mut rc, ename, reference_value(eref))!
				refs << reference_value(eref)
			}
			arr := vm.alloc_array(.reference, '[L' + c.name + ';', refs.len)!
			mut ao := vm.heap(arr)!
			for i, r in refs {
				ao.arr[i] = r
			}
			vm.set_static_slot_rc(mut rc, '$VALUES', reference_value(arr))!
		}
	}
	rc := vm.build_runtime_class(mut jc)!
	vm.inner.classes_sync.lock()
	defer {
		vm.inner.classes_sync.unlock()
	}
	if existing := vm.inner.classes[c.name] {
		return existing
	}
	vm.inner.classes[c.name] = rc
	return rc
}

pub fn (mut vm Vm) set_static_slot_rc(mut rc &RuntimeClass, name string, v JavaValue) ! {
	for i, e in rc.static_layout {
		if e.name == name {
			rc.statics[i] = v
			return
		}
	}
	return VmError{ kind: .runtime, message: 'static ${name} missing on ${rc.name}', offset: -1 }
}
